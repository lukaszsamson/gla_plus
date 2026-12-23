defmodule GlaPlus.Step75RegistryFuzzTest do
  @moduledoc """
  Generated programs with a Registry, unique or with duplicate keys, as
  in test/step75_hand_models_fuzz_test.exs:

    * used by three processes: register, unregister, lookup, keys,
      count, update_value, whereis_name;
    * whose processes end, by themselves or killed, with keys held.

  Both with the model of the Registry and with Elixir's own source.

  Every program has one outcome on the BEAM, and the model must have
  that one and no other. Where time is in the program, the model's
  clock moves only when nothing else can happen (`clock: :quiet`), and
  the program keeps 20 ms and more between any two moments.

      GLA_FUZZ_HAND=60 GLA_FUZZ_SEED=7 mix test test/step75_registry_fuzz_test.exs
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 3_600_000

  @helpers ~S"""
    def rop({:reg, k, v}) do
      case Registry.register(:fz_r, k, v) do
        {:ok, _} -> :ok
        {:error, {:already_registered, _}} -> :taken
      end
    end

    def rop({:unreg, k}), do: Registry.unregister(:fz_r, k)
    def rop({:lookup, k}), do: for({_, v} <- Registry.lookup(:fz_r, k), do: v)
    def rop(:keys), do: Registry.keys(:fz_r, self())
    def rop(:count), do: Registry.count(:fz_r)

    def rop({:values, k}), do: Registry.values(:fz_r, k, self())

    def rop({:dispatch, k}) do
      Registry.dispatch(:fz_r, k, fn entries -> Process.put(:fz_seen, for({_, v} <- entries, do: v)) end)
      Process.delete(:fz_seen)
    end

    def rop({:upd, k}) do
      Registry.update_value(:fz_r, k, &(&1 + 10))
    rescue
      ArgumentError -> :badarg
    end

    def rop({:whereis, k}) do
      is_pid(Registry.whereis_name({:fz_r, k}))
    rescue
      ArgumentError -> :badarg
    end

    def rhelper(parent) do
      receive do
        {:run, cmd} ->
          send(parent, {:ran, rop(cmd)})
          rhelper(parent)
      end
    end

    def rask(pid, cmd) do
      send(pid, {:run, cmd})

      receive do
        {:ran, r} -> r
      end
    end

    def nap(n) do
      receive do
      after
        n -> :ok
      end
    end

    def rend(pid, how) do
      ref = Process.monitor(pid)

      case how do
        :kill -> Process.exit(pid, :kill)
        r -> send(pid, {:end, r})
      end

      receive do
        {:DOWN, ^ref, _, _, r} ->
          nap(40)
          r
      end
    end

    def rhelper2(parent) do
      receive do
        {:run, cmd} ->
          send(parent, {:ran, rop(cmd)})
          rhelper2(parent)

        {:end, r} ->
          exit(r)
      end
    end
  """

  defp seed! do
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "20261130")
    :rand.seed(:exsss, {seed, seed, seed})
  end

  defp count, do: String.to_integer(System.get_env("GLA_FUZZ_HAND") || "8")

  defp check(programs, opts) do
    programs = Enum.uniq(programs)

    bad =
      for p <- programs,
          r = hd(Fuzz.Proc.compare([p], [helpers: @helpers] ++ opts)),
          r != :same,
          do: {p, r}

    assert bad == [],
           Enum.map_join(bad, "\n", fn {p, r} ->
             "#{p}   #{inspect(r, limit: 400, printable_limit: 4000)}"
           end)
  end

  # ---- Registry -------------------------------------------------------

  defp registry_program do
    kind = Enum.random([:unique, :duplicate])
    keys = [:a, :b, :c]

    {lines, _held} =
      Enum.map_reduce(1..(3 + :rand.uniform(6)), %{}, fn i, held ->
        actor = Enum.random([:me, :h1, :h2])
        mine = Map.get(held, actor, [])

        # (the same key twice by one process in a :duplicate registry is
        # not modelled: the generator does not ask for it)
        free = if kind == :duplicate, do: keys -- mine, else: keys

        cmd =
          Enum.random(
            for(k <- free, _ <- 1..2, do: {:reg, k, i}) ++
              for(k <- keys, do: {:unreg, k}) ++
              for(k <- keys, do: {:lookup, k}) ++
              for(k <- keys, do: {:upd, k}) ++
              for(k <- keys, do: {:whereis, k}) ++
              for(k <- keys, do: {:dispatch, k}) ++
              for(k <- keys, do: {:values, k}) ++
              [:keys, :keys, :count]
          )

        held =
          case cmd do
            {:reg, k, _} -> Map.put(held, actor, Enum.uniq([k | mine]))
            {:unreg, k} -> Map.put(held, actor, mine -- [k])
            _ -> held
          end

        call =
          if actor == :me,
            do: "rop(#{inspect(cmd)})",
            else: "rask(#{actor}, #{inspect(cmd)})"

        {"  r#{i} = #{call}", held}
      end)

    n = length(lines)

    """
    isolated(fn ->
      {:ok, _} = Registry.start_link(keys: #{inspect(kind)}, name: :fz_r)
      me = self()
      h1 = spawn_link(fn -> rhelper(me) end)
      h2 = spawn_link(fn -> rhelper(me) end)
    #{Enum.join(lines, "\n")}
      {#{Enum.map_join(1..n, ", ", &"r#{&1}")}, rop({:lookup, :a}), rop({:lookup, :b}), rop({:lookup, :c}), rop(:count)}
    end)
    """
  end

  @tag :full
  test "Registry: generated sequences of operations by three processes" do
    seed!()
    check(for(_ <- 1..(2 * count()), do: registry_program()), spawns: 6)
  end

  # (registry: :source -- Elixir's own Registry, translated, in place of
  # the model: the same programs, and the same seed)
  @tag :full
  test "Registry from Elixir's source: generated sequences of operations by three processes" do
    seed!()
    check(for(_ <- 1..(2 * count()), do: registry_program()), spawns: 6, registry: :source)
  end

  # (as above, and the processes end: asked to, with a reason, or killed)
  defp registry_ending_program do
    kind = Enum.random([:unique, :duplicate])
    keys = [:a, :b, :c]

    {lines, _} =
      Enum.map_reduce(1..(4 + :rand.uniform(6)), {%{}, [:h1, :h2, :h3]}, fn i, {held, alive} ->
        actor = Enum.random([:me | alive])
        mine = Map.get(held, actor, [])
        free = if kind == :duplicate, do: keys -- mine, else: keys

        cmd =
          Enum.random(
            for(k <- free, _ <- 1..3, do: {:reg, k, i}) ++
              for(k <- keys, do: {:unreg, k}) ++
              for(k <- keys, _ <- 1..2, do: {:lookup, k}) ++
              for(k <- keys, do: {:whereis, k}) ++
              for(k <- keys, do: {:dispatch, k}) ++
              [:keys, :count, :count] ++
              if(actor == :me,
                do: [],
                else: for(r <- ~w(normal boom shutdown kill kill)a, do: {:die, r})
              )
          )

        held =
          case cmd do
            {:reg, k, _} -> Map.put(held, actor, Enum.uniq([k | mine]))
            {:unreg, k} -> Map.put(held, actor, mine -- [k])
            _ -> held
          end

        case cmd do
          {:die, r} -> {"  r#{i} = rend(#{actor}, #{inspect(r)})", {held, alive -- [actor]}}
          _ when actor == :me -> {"  r#{i} = rop(#{inspect(cmd)})", {held, alive}}
          _ -> {"  r#{i} = rask(#{actor}, #{inspect(cmd)})", {held, alive}}
        end
      end)

    n = length(lines)

    """
    isolated(fn ->
      {:ok, _} = Registry.start_link(keys: #{inspect(kind)}, name: :fz_r)
      me = self()
      [h1, h2, h3] = for _ <- 1..3, do: spawn(fn -> rhelper2(me) end)
      _ = {h1, h2, h3}
    #{Enum.join(lines, "\n")}
      {#{Enum.map_join(1..n, ", ", &"r#{&1}")}, rop({:lookup, :a}), rop({:lookup, :b}), rop({:lookup, :c}), rop(:count), Process.alive?(Process.whereis(:fz_r))}
    end)
    """
  end

  @tag :full
  test "Registry: processes with keys end, by themselves or killed" do
    seed!()
    check(for(_ <- 1..(2 * count()), do: registry_ending_program()), spawns: 7)
  end

  @tag :full
  test "Registry from Elixir's source: processes with keys end, by themselves or killed" do
    seed!()
    check(for(_ <- 1..(2 * count()), do: registry_ending_program()), spawns: 7, registry: :source)
  end
end
