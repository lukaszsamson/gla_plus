defmodule GlaPlus.Step75RegistryFuzzTest do
  @moduledoc """
  Generated programs with a Registry, unique or with duplicate keys, as
  in test/step75_hand_models_fuzz_test.exs:

    * used by three processes: register, unregister, lookup, keys,
      count, update_value, whereis_name;
    * whose processes end, by themselves or killed, with keys held;
    * whose processes hold several keys, for the order of `keys/2`.

  All with the model of the Registry and with Elixir's own source.

  Every program has one outcome on the BEAM, and the model must have
  that one and no other. Where time is in the program, the model's
  clock moves only when nothing else can happen (`clock: :quiet`), and
  the program keeps 20 ms and more between any two moments.

      GLA_FUZZ_HAND=60 GLA_FUZZ_SEED=7 mix test test/step75_registry_fuzz_test.exs
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz
  alias GlaPlus.Fuzz.Race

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

  # ---- the order of keys/2 --------------------------------------------
  #
  # Elixir's documentation promises no order. The real one is the newest
  # registration first, for the registries that the model has (step 181 in
  # docs/STEP41.md), and the model gives that. The programs above seldom
  # ask a process with two keys. In these each process first registers two
  # or three, then come changes, and at the end the keys of all are read.
  # (A generator of its own: the programs above stay those of their seed.)
  defp registry_keys_program(partitions \\ [1, 2, 4]) do
    kind = Enum.random([:unique, :duplicate])
    actors = [:me, :h1]

    # (in a :unique registry no two processes want the same key at first)
    pools =
      if kind == :unique,
        do: %{me: [:a, :b, :c], h1: [:d, :e]},
        else: %{me: [:a, :b, :c], h1: [:a, :b, :c]}

    first =
      for actor <- actors, k <- Enum.take_random(pools[actor], Enum.random(2..3)), do: {actor, k}

    held = Enum.group_by(first, &elem(&1, 0), &elem(&1, 1))

    {changes, _held} =
      Enum.map_reduce(1..(1 + :rand.uniform(3)), held, fn i, held ->
        actor = Enum.random(actors)
        mine = held[actor]
        free = pools[actor] -- mine

        # (a key of its own again: refused in a :unique registry, not
        # modelled in a :duplicate one)
        again = if kind == :unique, do: mine, else: []

        cmd =
          Enum.random(
            for(k <- free, _ <- 1..2, do: {:reg, k, i}) ++
              for(k <- again, do: {:reg, k, i}) ++
              for(k <- mine, do: {:unreg, k}) ++
              [:keys]
          )

        mine =
          case cmd do
            {:reg, k, _} -> Enum.uniq([k | mine])
            {:unreg, k} -> mine -- [k]
            :keys -> mine
          end

        {{actor, cmd}, Map.put(held, actor, mine)}
      end)

    # (every process is asked before the changes too: one of them can
    # leave a process with one key)
    commands =
      for({actor, k} <- Enum.shuffle(first), do: {actor, {:reg, k, 0}}) ++
        for(actor <- actors, do: {actor, :keys}) ++ changes

    calls =
      Enum.map(commands, fn
        {:me, cmd} -> "rop(#{inspect(cmd)})"
        {actor, cmd} -> "rask(#{actor}, #{inspect(cmd)})"
      end)

    lines = for {call, i} <- Enum.with_index(calls, 1), do: "  r#{i} = #{call}"

    """
    isolated(fn ->
      {:ok, _} = Registry.start_link(keys: #{inspect(kind)}, name: :fz_r, partitions: #{Enum.random(partitions)})
      me = self()
      h1 = spawn_link(fn -> rhelper(me) end)
    #{Enum.join(lines, "\n")}
      {#{Enum.map_join(1..length(lines), ", ", &"r#{&1}")}, Registry.keys(:fz_r, me), Registry.keys(:fz_r, h1)}
    end)
    """
  end

  @tag :full
  test "Registry: the keys of a process, in their order" do
    seed!()
    check(for(_ <- 1..max(1, div(count(), 2)), do: registry_keys_program()), spawns: 5)
  end

  @tag :full
  test "Registry from Elixir's source: the keys of a process, in their order" do
    seed!()
    # (one partition: the source makes the names of several at run time)
    programs = for _ <- 1..max(1, div(count(), 4)), do: registry_keys_program([1])
    check(programs, spawns: 5, registry: :source)
  end

  # The control: a copy of the kernel in which keys/2 gives the oldest key
  # first. A program of each seed has to differ from the BEAM, and in
  # nothing but the order. (Fixed seeds, not the one of the day.)
  @reversed_keys {"RgKeys(S \\ {e}) \\o <<e.key>>", "<<e.key>> \\o RgKeys(S \\ {e})"}

  @tag :full
  test "generated programs find keys/2 in the wrong order, on every seed" do
    found =
      Race.with_kernel(@reversed_keys, fn ->
        for seed <- 1..5 do
          :rand.seed(:exsss, {seed, seed, seed})
          {seed, Enum.find(1..8, fn _ -> only_order_differs?(registry_keys_program()) end)}
        end
      end)

    IO.puts(
      "\nkeys/2 reversed: " <>
        Enum.map_join(found, ", ", fn {seed, k} -> "seed #{seed}: program #{k || "none"}" end)
    )

    for {seed, k} <- found, do: assert(k, "no program of seed #{seed} finds keys/2 reversed")
  end

  defp only_order_differs?(program) do
    case Fuzz.Proc.compare([program], helpers: @helpers, spawns: 5) do
      [:same] ->
        false

      [{:different, {:ok, {:ok, real}}, {:ok, {:ok, model}}}] ->
        assert sorted(real) == sorted(model), program
        true

      other ->
        flunk("#{program}   #{inspect(other, limit: 400, printable_limit: 4000)}")
    end
  end

  defp sorted(results),
    do: for(r <- Tuple.to_list(results), do: if(is_list(r), do: Enum.sort(r), else: r))
end
