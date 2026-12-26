defmodule GlaPlus.Step75HandModelsFuzzTest do
  @moduledoc """
  The parts of the model that are written by hand and not translated,
  compared with the BEAM on generated programs. Review round 11 found
  about thirty mistakes in them with probes; reading (round 10) had
  found five. These are the probes as generators (gen_statem and
  Registry have files of their own, step75_statem_fuzz_test.exs and
  step75_registry_fuzz_test.exs):

    * servers with names by `{:via, Registry, _}`: started, called,
      stopped, killed, started again under the name;
    * timers of a process: `send_after`, `start_timer`, cancel and read,
      waits in between, what arrives and in which order;
    * a `:pg` scope: join and leave with one process or a list,
      the members in their order, the groups.

  Every program has one outcome on the BEAM, and the model must have
  that one and no other. Where time is in the program, the model's
  clock moves only when nothing else can happen (`clock: :quiet`), and
  the program keeps 20 ms and more between any two moments.

      GLA_FUZZ_HAND=60 GLA_FUZZ_SEED=7 mix test test/step75_hand_models_fuzz_test.exs
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 3_600_000

  @helpers ~S"""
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

    def tnum(x) when is_integer(x), do: :left
    def tnum(x), do: x

    def take do
      receive do
        {:timeout, r, m} when is_reference(r) -> {:timeout, m}
        m -> m
      after
        0 -> :none
      end
    end

    def drain do
      case take() do
        :none -> []
        m -> [m | drain()]
      end
    end

    defmodule Vs do
      use GenServer
      def init(v), do: {:ok, v}
      def handle_call(:get, _from, v), do: {:reply, v, v}
      def handle_call({:stop, r}, _from, v), do: {:stop, r, :ok, v}
    end

    def via(k), do: {:via, Registry, {:fz_v, k}}

    def vop({:start, k, v}), do: vstart(via(k), v)
    def vop({:start_with, k, v}), do: vstart({:via, Registry, {:fz_v, k, v}}, v)

    def vop({:get, k}) do
      GenServer.call(via(k), :get)
    catch
      :exit, {r, _} -> {:exit, r}
    end

    def vop({:gstop, k}) do
      r = GenServer.stop(via(k))
      nap(40)
      r
    catch
      :exit, r -> {:exit, r}
    end

    def vop({:stop, k, r}) do
      case GenServer.whereis(via(k)) do
        nil ->
          :none

        pid ->
          ref = Process.monitor(pid)
          :ok = GenServer.call(pid, {:stop, r})

          receive do
            {:DOWN, ^ref, _, _, why} ->
              nap(40)
              why
          end
      end
    end

    def vop({:kill, k}) do
      case GenServer.whereis(via(k)) do
        nil -> :none
        pid -> rend(pid, :kill)
      end
    end

    def vop({:whereis, k}), do: is_pid(GenServer.whereis(via(k)))
    def vop({:lookup, k}), do: for({_, v} <- Registry.lookup(:fz_v, k), do: v)
    def vop(:count), do: Registry.count(:fz_v)

    defp vstart(name, v) do
      case GenServer.start(Vs, v, name: name) do
        {:ok, _} -> :ok
        {:error, {:already_started, pid}} -> {:taken, is_pid(pid)}
      end
    end

    def pidle do
      receive do
        {:end, r} -> exit(r)
      end
    end

    def members(group, all), do: Enum.map(:pg.get_members(:fz_pg, group), &index(&1, all, 0))
    defp index(x, [x | _], i), do: i
    defp index(x, [_ | t], i), do: index(x, t, i + 1)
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

  # (names by {:via, Registry, _}: servers started with one, called,
  # stopped and killed, and started again under the name)
  defp via_program do
    keys = [:a, :b]

    lines =
      for i <- 1..(4 + :rand.uniform(6)) do
        cmd =
          Enum.random(
            for(k <- keys, _ <- 1..3, do: {:start, k, i}) ++
              for(k <- keys, do: {:start_with, k, i}) ++
              for(k <- keys, _ <- 1..2, do: {:get, k}) ++
              for(k <- keys, r <- [:normal, :boom, :shutdown], do: {:stop, k, r}) ++
              for(k <- keys, do: {:gstop, k}) ++
              for(k <- keys, do: {:kill, k}) ++
              for(k <- keys, do: {:whereis, k}) ++
              for(k <- keys, do: {:lookup, k}) ++ [:count]
          )

        "  r#{i} = vop(#{inspect(cmd)})"
      end

    n = length(lines)

    """
    isolated(fn ->
      {:ok, _} = Registry.start_link(keys: :unique, name: :fz_v)
    #{Enum.join(lines, "\n")}
      {#{Enum.map_join(1..n, ", ", &"r#{&1}")}, vop({:lookup, :a}), vop({:lookup, :b}), vop(:count)}
    end)
    """
  end

  test "Registry: servers with names by via, started, called, stopped, killed, started again" do
    seed!()
    check(for(_ <- 1..(2 * count()), do: via_program()), spawns: 12)
  end

  @tag :full
  test "Registry from Elixir's source: servers with names by via" do
    seed!()
    check(for(_ <- 1..(2 * count()), do: via_program()), spawns: 12, registry: :source)
  end

  # ---- timers ---------------------------------------------------------
  #
  # The generator keeps the moments at which something is due and sets
  # no time and no wait that ends within 30 ms of one.

  defp clear?(moment, moments), do: Enum.all?(moments, &(abs(&1 - moment) >= 30))

  defp timer_program do
    {lines, _} =
      Enum.map_reduce(1..(4 + :rand.uniform(7)), {0, [], []}, fn i, {now, due, timers} ->
        times = Enum.filter([100, 150, 200, 300], &clear?(now + &1, due))
        naps = Enum.filter([70, 120, 260], &clear?(now + &1, due))

        options =
          for(d <- times, _ <- 1..2, do: {:set, d}) ++
            for(n <- naps, do: {:nap, n}) ++
            for(t <- timers, k <- [:cancel, :cancel, :read], do: {k, t}) ++ [:take, :take]

        case Enum.random(options) do
          {:set, d} ->
            line =
              Enum.random([
                "  t#{i} = Process.send_after(self(), :m#{i}, #{d})",
                "  t#{i} = Process.send_after(self(), :m#{i}, #{d})",
                "  t#{i} = :erlang.start_timer(#{d}, self(), :m#{i})",
                "  t#{i} = Process.send_after(gone, :m#{i}, #{d})"
              ])

            {line <> "\n  r#{i} = :set", {now, [now + d | due], ["t#{i}" | timers]}}

          {:nap, n} ->
            {"  r#{i} = nap(#{n})", {now + n, [now + n | due], timers}}

          {:cancel, t} ->
            {"  r#{i} = tnum(Process.cancel_timer(#{t}))", {now, due, timers}}

          {:read, t} ->
            {"  r#{i} = tnum(Process.read_timer(#{t}))", {now, due, timers}}

          :take ->
            {"  r#{i} = take()", {now, due, timers}}
        end
      end)

    n = length(lines)

    """
    isolated(fn ->
      {gone, ref} = spawn_monitor(fn -> :ok end)
      receive do {:DOWN, ^ref, _, _, _} -> :ok end
    #{Enum.join(lines, "\n")}
      nap(400)
      {#{Enum.map_join(1..n, ", ", &"r#{&1}")}, drain()}
    end)
    """
  end

  @tag :timing
  test "timers: send_after and start_timer, cancel and read, waits, what arrives" do
    seed!()
    programs = for _ <- 1..(3 * count()), do: timer_program()

    for {p, r} <-
          Fuzz.Proc.compare_isolated(programs, helpers: @helpers, timer_fires: 12, mailbox: 12) do
      assert r == :same, "#{p}   #{inspect(r, limit: 400, printable_limit: 4000)}"
    end
  end

  # ---- :pg ------------------------------------------------------------

  defp pg_program do
    procs = ~w(p1 p2 p3 me)a

    {lines, _in} =
      Enum.map_reduce(1..(3 + :rand.uniform(6)), %{g: [], h: [], dead: []}, fn i, members ->
        group = Enum.random([:g, :h])
        inside = members[group]
        outside = (procs -- inside) -- members.dead
        alive = (procs -- [:me]) -- members.dead

        options =
          [{:members, group}, {:leave, group, Enum.take_random(procs, :rand.uniform(2))}] ++
            for(p <- alive, do: {:die, p, Enum.random(~w(normal boom kill)a)}) ++
            if(outside == [],
              do: [],
              else: [
                {:join, group, Enum.take_random(outside, 1)},
                {:join, group, Enum.take_random(outside, :rand.uniform(length(outside)))}
              ]
            )

        case Enum.random(options) do
          {:members, group} ->
            {"  r#{i} = members(#{inspect(group)}, all)", members}

          {:die, p, how} ->
            members = %{g: members.g -- [p], h: members.h -- [p], dead: [p | members.dead]}
            {"  r#{i} = rend(#{p}, #{inspect(how)})", members}

          {kind, group, who} ->
            arg = if length(who) == 1 and :rand.uniform(2) == 1, do: hd(who), else: who
            code = arg |> inspect() |> String.replace(":", "")

            members =
              if kind == :join,
                do: %{members | group => who ++ inside},
                else: %{members | group => inside -- who}

            {"  r#{i} = :pg.#{kind}(:fz_pg, #{inspect(group)}, #{code})", members}
        end
      end)

    n = length(lines)

    """
    isolated(fn ->
      {:ok, _} = :pg.start_link(:fz_pg)
      me = self()
      [p1, p2, p3] = for _ <- 1..3, do: spawn(fn -> pidle() end)
      all = [p1, p2, p3, me]
    #{Enum.join(lines, "\n")}
      {#{Enum.map_join(1..n, ", ", &"r#{&1}")}, members(:g, all), members(:h, all), Enum.sort(:pg.which_groups(:fz_pg))}
    end)
    """
  end

  @tag :full
  test ":pg: generated joins and leaves, members that end, the members in their order" do
    seed!()
    check(for(_ <- 1..(2 * count()), do: pg_program()), spawns: 6)
  end
end
