defmodule GlaPlus.Step75HandModelsFuzzTest do
  @moduledoc """
  The parts of the model that are written by hand and not translated,
  compared with the BEAM on generated programs. Review round 11 found
  about thirty mistakes in them with probes; reading (round 10) had
  found five. These are the probes as generators:

    * a gen_statem whose callbacks return what the request carries:
      lists of actions made of timeouts of 0 and their cancels, a
      change of state, `next_event`, `postpone` and `{:postpone, false}`;
    * a Registry, unique or with duplicate keys, used by three
      processes: register, unregister, lookup, keys, count,
      update_value, whereis_name;
    * a `:pg` scope: join and leave with one process or a list,
      the members in their order, the groups.

    * a gen_statem with a function per state, enter calls and
      `terminate/3`, whose timeouts fire: the time of each kind is its
      own, so that no two things happen at one moment;
    * a Registry whose processes end, by themselves or killed, with
      keys held;
    * timers of a process: `send_after`, `start_timer`, cancel and read,
      waits in between, what arrives and in which order;
    * servers with names by `{:via, Registry, _}`: started, called,
      stopped, killed, started again under the name.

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
    defmodule Am do
      @behaviour :gen_statem
      def callback_mode, do: :handle_event_function
      def init(_), do: {:ok, :a, []}

      def handle_event({:call, from}, :get, s, log),
        do: {:keep_state_and_data, [{:reply, from, {s, Enum.reverse(log)}}]}

      def handle_event(_type, {:stay, actions}, _s, _log), do: {:keep_state_and_data, actions}
      def handle_event(_type, {:goto, s, actions}, _s, log), do: {:next_state, s, log, actions}
      def handle_event(type, content, s, log), do: {:keep_state, [{s, type, content} | log]}
    end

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

    def idle do
      receive do
        :never -> :ok
      end
    end

    def nap(n) do
      receive do
      after
        n -> :ok
      end
    end

    defmodule Sf do
      @behaviour :gen_statem
      def callback_mode, do: [:state_functions, :state_enter]
      def init(plan), do: {:ok, :a, {plan, []}}
      def a(t, c, d), do: ev(:a, t, c, d)
      def b(t, c, d), do: ev(:b, t, c, d)
      def c(t, c, d), do: ev(:c, t, c, d)

      defp ev(s, :enter, old, {plan, log}),
        do: {:keep_state, {plan, [{:enter, old, s} | log]}, Map.get(plan, s, [])}

      defp ev(s, {:call, from}, :get, {_, log}),
        do: {:keep_state_and_data, [{:reply, from, {s, Enum.reverse(log)}}]}

      defp ev(_s, {:call, from}, {:stop, r}, d), do: {:stop_and_reply, r, [{:reply, from, :ok}], d}
      defp ev(_s, _t, {:stay, actions}, _d), do: {:keep_state_and_data, actions}
      defp ev(_s, _t, {:goto, s2, actions}, d), do: {:next_state, s2, d, actions}
      defp ev(_s, _t, {:again, actions}, d), do: {:repeat_state, d, actions}
      defp ev(s, t, c, {plan, log}), do: {:keep_state, {plan, [{s, t, c} | log]}}

      def terminate(reason, s, {plan, log}), do: send(plan.owner, {:terminated, reason, s, length(log)})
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

  # ---- gen_statem: actions -------------------------------------------

  defp action(depth) do
    simple = [
      "{:state_timeout, 0, :s#{:rand.uniform(2)}}",
      "{:state_timeout, 0, :s#{:rand.uniform(2)}}",
      "{{:timeout, :n#{:rand.uniform(2)}}, 0, :x#{:rand.uniform(2)}}",
      "{{:timeout, :n#{:rand.uniform(2)}}, 0, :x#{:rand.uniform(2)}}",
      "{:timeout, 0, :e#{:rand.uniform(2)}}",
      "{:timeout, 0, :e#{:rand.uniform(2)}}",
      "{:state_timeout, :cancel}",
      "{{:timeout, :n#{:rand.uniform(2)}}, :cancel}",
      "{:timeout, :cancel}",
      "{:state_timeout, :infinity, :never}",
      "{:state_timeout, :update, :u#{:rand.uniform(2)}}",
      "{{:timeout, :n#{:rand.uniform(2)}}, :update, :u#{:rand.uniform(2)}}",
      "{:timeout, :update, :u#{:rand.uniform(2)}}",
      "{:state_timeout, 5000, :late}",
      "{{:timeout, :n#{:rand.uniform(2)}}, 5000, :late}",
      "{:next_event, :internal, :mark#{:rand.uniform(2)}}",
      "{:postpone, false}"
    ]

    if depth > 0 and :rand.uniform(3) == 1,
      do: "{:next_event, :internal, #{result(depth - 1, false)}}",
      else: Enum.random(simple)
  end

  # (an event that is postponed comes back when the state changes: one
  # that changes the state itself, or inserts an event that does, would
  # come back for ever)
  defp result(depth, cast?) do
    actions = for _ <- 1..:rand.uniform(3), do: action(depth)

    case :rand.uniform(3) do
      1 ->
        "{:goto, :#{Enum.random(~w(a b c))}, [#{Enum.join(actions, ", ")}]}"

      2 when cast? ->
        flat = for _ <- 1..:rand.uniform(3), do: action(0)
        "{:stay, [#{Enum.join(Enum.shuffle([":postpone" | flat]), ", ")}]}"

      _ ->
        "{:stay, [#{Enum.join(actions, ", ")}]}"
    end
  end

  defp statem_program do
    casts = for _ <- 1..(1 + :rand.uniform(3)), do: "  :gen_statem.cast(s, #{result(2, true)})"

    "isolated(fn ->\n  {:ok, s} = :gen_statem.start_link(Am, [], [])\n#{Enum.join(casts, "\n")}\n  :gen_statem.call(s, :get)\nend)\n"
  end

  @tag :full
  test "gen_statem: generated lists of actions (timeouts of 0, cancels, next_event, postpone)" do
    seed!()
    check(for(_ <- 1..(3 * count()), do: statem_program()), [])
  end

  # ---- gen_statem: a function per state, enter calls, timeouts that fire
  #
  # Casts are sent together, then the program waits 600 ms. A timeout a
  # cast sets has the time of its kind (100, 150, 200, 250); one that
  # the entry of a state sets has 130 or 135, counted from that entry.
  # What a timeout carries is a mark or a change of state with actions
  # that set no further time: so no two things are due within 20 ms.

  defp mark, do: ":k#{:rand.uniform(3)}"

  defp untimed do
    Enum.random([
      "{:next_event, :internal, #{mark()}}",
      "{:state_timeout, :cancel}",
      "{{:timeout, :n#{:rand.uniform(2)}}, :cancel}",
      "{:timeout, :cancel}",
      "{:state_timeout, :update, #{mark()}}",
      "{{:timeout, :n#{:rand.uniform(2)}}, :update, #{mark()}}",
      "{:timeout, :update, #{mark()}}",
      "{:postpone, false}"
    ])
  end

  defp carried do
    flat = for _ <- 1..(:rand.uniform(3) - 1)//1, do: untimed()

    Enum.random([
      mark(),
      mark(),
      "{:goto, :#{Enum.random(~w(a b c))}, [#{Enum.join(flat, ", ")}]}",
      "{:again, [#{Enum.join(flat, ", ")}]}",
      "{:stay, [#{Enum.join(flat, ", ")}]}"
    ])
  end

  defp timed do
    Enum.random([
      "{:state_timeout, 100, #{carried()}}",
      "{{:timeout, :n1}, 150, #{carried()}}",
      "{{:timeout, :n2}, 200, #{carried()}}",
      "{:timeout, 250, #{carried()}}",
      "{:state_timeout, 0, #{mark()}}",
      "{{:timeout, :n#{:rand.uniform(2)}}, 0, #{mark()}}"
    ])
  end

  defp sf_cast(postpone?) do
    actions =
      for _ <- 1..:rand.uniform(3), do: if(:rand.uniform(2) == 1, do: timed(), else: untimed())

    case :rand.uniform(6) do
      1 when postpone? ->
        "{:stay, [#{Enum.join([":postpone" | for(_ <- 1..2, do: untimed())], ", ")}]}"

      x when x <= 3 ->
        "{:goto, :#{Enum.random(~w(a b c))}, [#{Enum.join(actions, ", ")}]}"

      4 ->
        "{:again, [#{Enum.join(actions, ", ")}]}"

      _ ->
        "{:stay, [#{Enum.join(actions, ", ")}]}"
    end
  end

  defp entry do
    Enum.random([
      "[]",
      "[]",
      "[{:state_timeout, 130, #{mark()}}]",
      "[{:timeout, 135, #{mark()}}]",
      "[{{:timeout, :n1}, :cancel}]",
      "[{:state_timeout, 130, #{mark()}}, {{:timeout, :n2}, :cancel}]"
    ])
  end

  defp sf_program do
    rounds =
      for _ <- 1..:rand.uniform(3) do
        casts = for _ <- 1..:rand.uniform(2), do: "  :gen_statem.cast(s, #{sf_cast(true)})"
        Enum.join(casts ++ ["  nap(600)"], "\n")
      end

    stop = Enum.random([":normal", ":shutdown", "{:shutdown, :x}"])

    """
    isolated(fn ->
      Process.flag(:trap_exit, true)
      plan = %{owner: self(), a: #{entry()}, b: #{entry()}, c: #{entry()}}
      {:ok, s} = :gen_statem.start_link(Sf, plan, [])
    #{Enum.join(rounds, "\n")}
      got = :gen_statem.call(s, :get)
      :ok = :gen_statem.call(s, {:stop, #{stop}})
      t = receive do {:terminated, r, st, n} -> {r, st, n} after 1000 -> :none end
      e = receive do {:EXIT, ^s, r} -> r after 1000 -> :none end
      {got, t, e}
    end)
    """
  end

  @tag :full
  test "gen_statem: a function per state, enter calls, timeouts that fire, terminate/3" do
    seed!()
    check(for(_ <- 1..(3 * count()), do: sf_program()), mailbox: 8, timer_fires: 12)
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
    check(for(_ <- 1..(3 * count()), do: timer_program()), timer_fires: 12, mailbox: 12)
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
