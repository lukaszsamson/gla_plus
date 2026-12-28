defmodule GlaPlus.Step74Review11Test do
  @moduledoc """
  Review round 11 (BUGS_FABLE.txt, BUGS_ASTRA.txt): the loops of
  GenServer and gen_statem, the process primitives, Registry and :pg as
  the kernel has them, against the BEAM; and what a finished run is.

  Every program here is run on the BEAM and in the model and the two are
  compared (`Fuzz.Proc.compare/2`), except where the BEAM has a race:
  there the scenario is checked and its outcomes are looked at.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Fuzz}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  @helpers ~S"""
    defmodule Gs do
      use GenServer
      def init({:ret, v}), do: v
      def init(s), do: {:ok, s}
      def handle_call({:ret, v}, _from, _s), do: v
      def handle_call(:get, _from, s), do: {:reply, s, s}
      def handle_call(:stop, _from, s), do: {:stop, :normal, :stopping, s}
      def handle_call(:shape, {_pid, tag}, s), do: {:reply, {is_reference(tag), match?([:alias | _], tag)}, s}
      def handle_call(:own_tag, {pid, _tag}, s) do
        GenServer.reply({pid, :my_tag}, :hello)
        {:reply, :ok, s}
      end
      def handle_cast({:ret, v}, _s), do: v
      def handle_cast({:put, v}, _s), do: {:noreply, v}
      def handle_info({:ret, v}, _s), do: v
      def handle_info(_, s), do: {:noreply, s}
      def terminate(reason, {:tell, to}), do: send(to, {:terminated, reason})
      def terminate(_, _), do: :ok
    end

    defmodule Bare do
      use GenServer
      def init(s), do: {:ok, s}
    end

    defmodule Sm do
      @behaviour :gen_statem
      def callback_mode, do: :handle_event_function
      def init({:ret, v}), do: v
      def init({:raise, r}), do: :erlang.error(r)
      def init(d), do: {:ok, :a, d}
      def handle_event({:call, from}, :get, s, d), do: {:keep_state_and_data, [{:reply, from, {s, d}}]}
      def handle_event({:call, from}, {:ret, v}, _s, _d), do: v.(from)
      def handle_event(:cast, {:ret, v}, _s, _d), do: v
      def handle_event(:cast, {:throw, v}, _s, _d), do: throw(v)
      def handle_event(:cast, :add, :s, d), do: {:keep_state, add(d, 1), [:postpone, {:postpone, false}]}
      def handle_event(:cast, :add, :t, d), do: {:keep_state, add(d, 10)}
      def handle_event(:internal, {:ret, v}, _s, _d), do: v
      def handle_event(:internal, :inc, _s, d), do: {:keep_state, add(d, 1)}
      def handle_event(:internal, {:goto, s}, _s, d), do: {:next_state, s, d}
      def handle_event(type, content, s, d) when type != :info, do: {:keep_state, log(d, {s, type, content})}
      def handle_event(:info, _, _s, _d), do: :keep_state_and_data
      def terminate(reason, state, {:tell, to, _}), do: send(to, {:terminated, reason, state})
      def terminate(_, _, _), do: :ok
      defp add({:tell, to, n}, k), do: {:tell, to, n + k}
      defp add(n, k) when is_integer(n), do: n + k
      defp log({:tell, to, l}, x), do: {:tell, to, l ++ [x]}
      defp log(l, x) when is_list(l), do: l ++ [x]
    end
  """

  defp same(source, opts \\ []) do
    assert Fuzz.Proc.compare([source], [helpers: @helpers, spawns: 8] ++ opts) == [:same]
  end

  # Each alternative has its own BEAM process and starts from the same
  # initial model state with the original spawn budget.
  defp same_choices(programs) do
    results = Fuzz.Proc.compare(programs, helpers: @helpers, spawns: 8, choices: true)
    assert results == List.duplicate(:same, length(programs))
  end

  describe "GenServer" do
    @tag :full
    test "a bad return value: terminate/2 runs, with the state as it was" do
      for request <- [
            "GenServer.call(p, {:ret, :junk})",
            "GenServer.cast(p, {:ret, :junk})",
            "send(p, {:ret, :junk})"
          ] do
        """
        isolated(fn ->
          Process.flag(:trap_exit, true)
          {:ok, p} = GenServer.start_link(Gs, {:tell, self()})
          r = try do #{request} catch :exit, e -> e end
          x = receive do {:EXIT, ^p, why} -> why end
          t = receive do {:terminated, why} -> why after 0 -> :none end
          {is_pid(r) or r, x, t}
        end)
        """
      end
      |> same_choices()
    end

    @tag :full
    test "{:stop, reason, reply, state}: the caller has the reply after terminate/2 has run" do
      same("""
      isolated(fn ->
        {:ok, p} = GenServer.start_link(Gs, {:tell, self()})
        r = GenServer.call(p, :stop)
        {r, receive do {:terminated, _} -> :terminate_first after 0 -> :reply_first end}
      end)
      """)
    end

    @tag :full
    test "init/1 returning {:error, reason}: start_link gives that, the process ends normally" do
      for {mod, start} <- [
            {"Gs", "GenServer.start_link(Gs, {:ret, {:error, :why}})"},
            {"Sm", ":gen_statem.start_link(Sm, {:ret, {:error, :why}}, [])"}
          ] do
        """
        isolated(fn ->
          #{mod}
          r = #{start}
          # (not trapping exits: a reason other than normal would end this process)
          Process.flag(:trap_exit, true)
          {r, receive do {:EXIT, _, why} -> why after 0 -> :no_exit end}
        end)
        """
      end
      |> same_choices()
    end

    @tag :full
    test "{:\"$gen_cast\", message} sent as a plain message is a cast" do
      same_choices([
        """
        isolated(fn ->
          {:ok, p} = GenServer.start_link(Gs, 0)
          send(p, {:"$gen_cast", {:put, :viaraw}})
          GenServer.call(p, :get)
        end)
        """,
        """
        isolated(fn ->
          {:ok, p} = :gen_statem.start_link(Sm, [], [])
          send(p, {:"$gen_cast", :hello})
          :gen_statem.call(p, :get)
        end)
        """
      ])
    end

    test "the tag of a call is [:alias | reference]; a tag of the program's own is sent as it is" do
      same("""
      isolated(fn ->
        {:ok, p} = GenServer.start_link(Gs, 0)
        a = GenServer.call(p, :shape)
        b = GenServer.call(p, :own_tag)
        {a, b, receive do m -> m after 0 -> :none end}
      end)
      """)
    end

    @tag :full
    test "{name, node()} is the process with that name" do
      same("""
      isolated(fn ->
        {:ok, p} = GenServer.start_link(Gs, 0, name: :r11_nn)
        a = GenServer.call({:r11_nn, node()}, :get)
        GenServer.cast({:r11_nn, node()}, {:put, 5})
        b = GenServer.call(p, :get)
        c = GenServer.whereis({:r11_nn, node()}) == p
        d = GenServer.whereis({:r11_nobody, node()})
        send({:r11_nobody, node()}, :dropped)
        r = Process.monitor({:r11_nn, node()})
        GenServer.stop(p)
        e = receive do {:DOWN, ^r, :process, who, why} -> {who, why} end
        {a, b, c, d, e}
      end)
      """)
    end

    @tag :full
    test "arguments GenServer.call/3 has no clause for" do
      same("""
      isolated(fn ->
        {:ok, p} = GenServer.start_link(Gs, 0)
        a = try do GenServer.call(p, :get, :soon) rescue e -> e.__struct__ end
        b = try do GenServer.call(123, :get) rescue e -> e.__struct__ end
        {a, b}
      end)
      """)
    end

    @tag :full
    test "a value thrown by a callback with a timeout or an action is that result" do
      same("""
      isolated(fn ->
        {:ok, p} = :gen_statem.start_link(Sm, 0, [])
        :gen_statem.cast(p, {:throw, {:keep_state_and_data, [{:next_event, :internal, :inc}]}})
        :gen_statem.call(p, :get)
      end)
      """)
    end
  end

  describe "gen_statem" do
    @tag :full
    test "terminate/3 runs: after a stop, after an error, after a bad return" do
      for request <- [
            ":gen_statem.call(p, {:ret, fn from -> {:stop_and_reply, :why, [{:reply, from, :stopping}]} end})",
            ":gen_statem.cast(p, {:ret, {:stop, :because}})",
            ":gen_statem.cast(p, {:ret, :junk})",
            ":gen_statem.stop(p)"
          ] do
        """
        isolated(fn ->
          Process.flag(:trap_exit, true)
          {:ok, p} = :gen_statem.start_link(Sm, {:tell, self(), 0}, [])
          r = #{request}
          x = receive do {:EXIT, ^p, why} -> why end
          t = receive do {:terminated, why, state} -> {why, state} after 0 -> :none end
          {r, x, t}
        end)
        """
      end
      |> same_choices()
    end

    @tag :full
    test "a timeout of 0 is a timeout still: a change of state, a cancel, a new time take it away" do
      for actions <- [
            # the state changes before the state timeout is taken
            "[{:state_timeout, 0, :s}, {:next_event, :internal, {:goto, :b}}]",
            # cancelled, replaced
            "[{:state_timeout, 0, :s0}, {:next_event, :internal, {:ret, {:keep_state_and_data, [{:state_timeout, :cancel}]}}}]",
            "[{{:timeout, :n}, 0, :bump}, {:next_event, :internal, {:ret, {:keep_state_and_data, [{{:timeout, :n}, :cancel}]}}}]",
            "[{{:timeout, :n}, 0, :n0}, {:next_event, :internal, {:ret, {:keep_state_and_data, [{{:timeout, :n}, 0, :n1}]}}}]",
            # the event timeout goes with the first event, another timeout included
            "[{:state_timeout, 0, :s}, {{:timeout, :n1}, 0, :n}, {:timeout, 0, :e}]",
            "[{:timeout, 0, :e}, {:state_timeout, 0, :s}]",
            "[{:timeout, 0, :e}]"
          ] do
        """
        isolated(fn ->
          {:ok, p} = :gen_statem.start_link(Sm, [], [])
          :gen_statem.cast(p, {:ret, {:keep_state_and_data, #{actions}}})
          :gen_statem.call(p, :get)
        end)
        """
      end
      |> same_choices()
    end

    @tag :full
    test "the last of :postpone and {:postpone, false} counts" do
      same("""
      isolated(fn ->
        {:ok, p} = :gen_statem.start_link(Sm, {:ret, {:ok, :s, 0}}, [])
        :gen_statem.cast(p, :add)
        :gen_statem.cast(p, {:ret, {:next_state, :t, 100}})
        :gen_statem.call(p, :get)
      end)
      """)
    end

    @tag :full
    test "a state and data named :\"$keep\" are a state and data" do
      same("""
      isolated(fn ->
        {:ok, p} = :gen_statem.start_link(Sm, 0, [])
        :gen_statem.cast(p, {:ret, {:next_state, :"$keep", :"$keep"}})
        :gen_statem.call(p, :get)
      end)
      """)
    end

    @tag :full
    test "the reasons gen_statem ends with" do
      for request <- [
            ":gen_statem.cast(p, {:ret, :junk})",
            ":gen_statem.call(p, {:ret, fn from -> {:stop_and_reply, :r, [{:reply, from, :x}, :postpone]} end})",
            ":gen_statem.cast(p, {:ret, {:keep_state_and_data, [{:timeout, -1, :e}]}})"
          ] do
        """
        isolated(fn ->
          Process.flag(:trap_exit, true)
          {:ok, p} = :gen_statem.start_link(Sm, 0, [])
          r = try do #{request} catch :exit, e -> e end
          {is_tuple(r) or r, receive do {:EXIT, ^p, why} -> why end}
        end)
        """
      end
      |> same_choices()

      # (an error in init/1: start_link gives the reason as it was raised)
      for arg <- ["{:ret, :junk}", "{:raise, :why}"] do
        """
        isolated(fn ->
          Process.flag(:trap_exit, true)
          r = :gen_statem.start_link(Sm, #{arg}, [])
          {r, receive do {:EXIT, _, why} -> why after 0 -> :no_exit end}
        end)
        """
      end
      |> same_choices()
    end

    @tag :full
    test ":gen_statem.call/2 names its timeout in the exit reason" do
      same("""
      isolated(fn ->
        {pid, ref} = spawn_monitor(fn -> :ok end)
        receive do {:DOWN, ^ref, _, _, _} -> :ok end
        a = try do :gen_statem.call(pid, :x) catch :exit, e -> e end
        b = try do :gen_server.call(pid, :x) catch :exit, e -> e end
        c = try do GenServer.call(pid, :x) catch :exit, e -> e end
        {a, b, c}
      end)
      """)
    end
  end

  describe "process primitives" do
    @tag :full
    test "Process.monitor(self()) is a reference and nothing else" do
      same("""
      isolated(fn ->
        r = Process.monitor(self())
        a = Process.demonitor(r, [:info])
        s = Process.monitor(self(), alias: :demonitor)
        send(s, :hi)
        {a, receive do m -> m after 0 -> :none end, Process.unalias(s)}
      end)
      """)
    end

    @tag :full
    test "Process.exit(self(), :normal), as the running Elixir has it" do
      same_choices([
        """
        isolated(fn ->
          Process.exit(self(), :normal)
          receive do :never -> :x after 0 -> :survived end
        end)
        """,
        """
        isolated(fn ->
          Process.flag(:trap_exit, true)
          Process.exit(self(), :hello)
          receive do {:EXIT, _, why} -> why after 0 -> :none end
        end)
        """
      ])
    end

    @tag :full
    test "the table of a dead process is its heir's before the DOWN arrives" do
      same("""
      isolated(fn ->
        me = self()
        {pid, ref} = spawn_monitor(fn ->
          :ets.new(:r11_heir, [:named_table, {:heir, me, :hd}])
          receive do :go -> :ok end
        end)
        send(pid, :go)
        next = fn -> receive do
          {:"ETS-TRANSFER", _, _, data} -> {:ets, data}
          {:DOWN, ^ref, _, _, why} -> {:down, why}
        end end
        {next.(), next.()}
      end)
      """)
    end

    @tag :full
    test "no timer for a pid that is gone; a timer goes with its process" do
      same("""
      isolated(fn ->
        {pid, mr} = spawn_monitor(fn -> :ok end)
        receive do {:DOWN, ^mr, _, _, _} -> :ok end
        r = Process.send_after(pid, :m, 5000)
        a = Process.cancel_timer(r)
        {pid2, mr2} = spawn_monitor(fn -> receive do :go -> :ok end end)
        t = Process.send_after(pid2, :m, 5000)
        send(pid2, :go)
        receive do {:DOWN, ^mr2, _, _, _} -> :ok end
        {a, Process.read_timer(t), Process.cancel_timer(t)}
      end)
      """)
    end

    @tag :full
    test "{name, node()} as the destination of a message" do
      same("""
      isolated(fn ->
        Process.register(self(), :r11_me)
        send({:r11_me, node()}, :hello)
        receive do m -> m after 0 -> :none end
      end)
      """)
    end
  end

  describe "Registry" do
    @tag :full
    test "a process with keys that ends, with any reason, leaves the registry and its starter alone" do
      for how <- ["exit(:boom)", "receive do :never -> :ok end"] do
        same("""
        isolated(fn ->
          {:ok, reg} = Registry.start_link(keys: :duplicate, name: :r11_reg)
          me = self()
          {p, r} = spawn_monitor(fn ->
            {:ok, part} = Registry.register(:r11_reg, :a, 1)
            send(me, {:registered, part == reg, is_pid(part)})
            #{how}
          end)
          shape = receive do {:registered, same, pid} -> {same, pid} end
          Process.exit(p, :kill)
          why = receive do {:DOWN, ^r, _, ^p, why} -> why end
          {shape, why in [:boom, :killed], Process.alive?(reg), Process.whereis(:r11_reg) == reg}
        end)
        """)
      end
    end

    @tag :full
    test "the registry is a supervisor: who can end it, and what the processes with keys get" do
      # an exit signal from a process that did not start it is ignored
      same("""
      isolated(fn ->
        me = self()
        {:ok, reg} = Registry.start_link(keys: :unique, name: :r11_reg)
        {q, r} = spawn_monitor(fn -> Process.exit(reg, :boom) end)
        receive do {:DOWN, ^r, _, ^q, _} -> :ok end
        send(me, :sync)
        receive do :sync -> :ok end
        Process.alive?(reg)
      end)
      """)

      # its starter ends: the registry ends, the processes with keys get :shutdown
      for ending <- ["Supervisor.stop(reg)", "GenServer.stop(reg)", "Process.exit(reg, :boom)"] do
        same("""
        isolated(fn ->
          Process.flag(:trap_exit, true)
          me = self()
          {:ok, reg} = Registry.start_link(keys: :unique, name: :r11_reg)
          {q, r} = spawn_monitor(fn ->
            Process.flag(:trap_exit, true)
            {:ok, _} = Registry.register(:r11_reg, :k, 1)
            send(me, :ready)
            receive do {:EXIT, _, why} -> exit({:got, why}) end
          end)
          receive do :ready -> :ok end
          rr = Process.monitor(reg)
          try do #{ending} catch :exit, _ -> :ok end
          a = receive do {:DOWN, ^r, _, ^q, why} -> why end
          b = receive do {:DOWN, ^rr, _, _, why} -> why end
          {a, b}
        end)
        """)
      end
    end

    @tag :full
    test "lookup/2 and dispatch/3 in the order of registration, keys/2 the newest first" do
      same("""
      isolated(fn ->
        me = self()
        {:ok, _} = Registry.start_link(keys: :duplicate, name: :r11_reg)
        for v <- [:c, :a, :b] do
          spawn_link(fn ->
            {:ok, _} = Registry.register(:r11_reg, :k, v)
            send(me, :ok)
            receive do :never -> :ok end
          end)
          receive do :ok -> :ok end
        end
        for k <- [:x, :z, :y], do: {:ok, _} = Registry.register(:r11_reg, k, k)
        Registry.unregister(:r11_reg, :z)
        {:ok, _} = Registry.register(:r11_reg, :w, 1)
        Registry.dispatch(:r11_reg, :k, fn entries -> send(me, {:seen, for({_, v} <- entries, do: v)}) end)
        {for({_, v} <- Registry.lookup(:r11_reg, :k), do: v), Registry.keys(:r11_reg, self()),
         receive do {:seen, vs} -> vs end}
      end)
      """)
    end

    @tag :full
    test "whereis_name/1: of a unique registry, and nobody once the process has ended" do
      same("""
      isolated(fn ->
        {:ok, _} = Registry.start_link(keys: :duplicate, name: :r11_dup)
        {:ok, _} = Registry.register(:r11_dup, :k, 1)
        a = try do Registry.whereis_name({:r11_dup, :k}) rescue e -> e.__struct__ end
        {:ok, _} = Registry.start_link(keys: :unique, name: :r11_uni)
        {p, r} = spawn_monitor(fn -> {:ok, _} = Registry.register(:r11_uni, :k, 1) end)
        receive do {:DOWN, ^r, _, ^p, _} -> :ok end
        {a, Registry.whereis_name({:r11_uni, :k}), Registry.whereis_name({:r11_uni, :k, :v})}
      end)
      """)
    end

    @tag :full
    test "update_value/3 writes the entry even if its function unregistered the key" do
      same("""
      isolated(fn ->
        {:ok, _} = Registry.start_link(keys: :unique, name: :r11_reg)
        {:ok, _} = Registry.register(:r11_reg, :k, 1)
        r = Registry.update_value(:r11_reg, :k, fn _ -> Registry.unregister(:r11_reg, :k); 2 end)
        {r, for({_, v} <- Registry.lookup(:r11_reg, :k), do: v)}
      end)
      """)
    end
  end

  describe ":pg" do
    @tag :full
    test "the newest member first; a list in its own order" do
      same("""
      isolated(fn ->
        {:ok, _} = :pg.start_link(:r11_pg)
        me = self()
        [p1, p2, p3, p4] = for _ <- 1..4, do: spawn_link(fn -> receive do :never -> :ok end end)
        :ok = :pg.join(:r11_pg, :g, p2)
        :ok = :pg.join(:r11_pg, :g, p1)
        :ok = :pg.join(:r11_pg, :g, [p3, p4])
        :ok = :pg.join(:r11_pg, :g, me)
        a = Enum.map(:pg.get_members(:r11_pg, :g), &Enum.find_index([p1, p2, p3, p4, me], fn x -> x == &1 end))
        :ok = :pg.leave(:r11_pg, :g, p3)
        b = Enum.map(:pg.get_local_members(:r11_pg, :g), &Enum.find_index([p1, p2, p3, p4, me], fn x -> x == &1 end))
        {a, b}
      end)
      """)
    end

    @tag :full
    test "no scope: nobody is a member, join and leave are calls to nobody; empty lists" do
      same("""
      isolated(fn ->
        a = :pg.get_members(:r11_absent, :g)
        b = :pg.get_local_members(:r11_absent, :g)
        c = try do :pg.join(:r11_absent, :g, self()) catch :exit, e -> e end
        d = try do :pg.leave(:r11_absent, :g, self()) catch :exit, e -> e end
        {:ok, _} = :pg.start_link(:r11_pg)
        f = :pg.leave(:r11_pg, :g, [])
        {a, b, c, d, f, :pg.which_groups(:r11_pg)}
      end)
      """)
    end
  end

  describe "what a finished run is" do
    @files ["test/fixtures/review11.ex"]

    @tag :full
    test "a run with a timer that will still fire has not ended" do
      scenario = %{
        name: "r11_ticker",
        files: @files,
        servers: [srv: {Fix.R11.Ticker, 0}],
        clients: [alice: {Fix.R11.Client, :nop, [{:pid, :srv}]}]
      }

      r = Check.run(Map.put(scenario, :checks, [:one_outcome]))
      assert r.kind == :pass, Check.format(r)

      r = Check.run(Map.put(scenario, :finally, [{Fix.R11.Client, :ticked}]))
      assert r.kind == :pass, Check.format(r)

      # (the timer that is left is still seen, the moment before it fires)
      r = Check.run(Map.put(scenario, :checks, [:no_leftover_timers]))
      assert r.kind == :counterexample and r.property == "no_leftover_timers", Check.format(r)
    end

    @tag :full
    test ":one_outcome tells a server that has ended from one that has not" do
      r =
        Check.run(%{
          name: "r11_maybe_stop",
          files: @files,
          servers: [srv: {Fix.R11.Ticker, 0}],
          clients: [alice: {Fix.R11.Client, :maybe_stop, [{:pid, :srv}]}],
          timer_budgets: %{"review11.ex:8" => 0},
          checks: [:one_outcome]
        })

      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
    end

    @tag :full
    test "{:pid, name} inside a map argument is that process's pid" do
      r =
        Check.run(%{
          name: "r11_map_arg",
          files: @files,
          clients: [
            alice: {Fix.R11.Client, :via_map, [%{srv: {:pid, :bob}}]},
            bob: {Fix.R11.Client, :via_map, [%{srv: {:pid, :bob}}]}
          ],
          checks: [:one_outcome]
        })

      assert r.kind == :pass, Check.format(r)
      assert [%{alice: {:ok, {true, false}}, bob: {:ok, {true, true}}}] = r.terminals
    end

    @tag :full
    test "calls whose timeouts the scenario allows are not a wait cycle" do
      scenario = %{
        name: "r11_peers",
        files: @files,
        servers: [srva: {Fix.R11.Peer, {:pid, :srvb}}, srvb: {Fix.R11.Peer, {:pid, :srva}}],
        clients: [alice: {Fix.R11.Client, :go, [{:pid, :srva}]}],
        bounds: %{max_call_timeouts: 2},
        checks: [:one_outcome]
      }

      r = Check.run(scenario)
      refute r.kind == :counterexample and r.property == "NoWaitCycle", Check.format(r)
      assert Enum.any?(r.terminals, &match?(%{alice: {:ok, :timed_out}}, &1)), Check.format(r)

      # with no timeouts allowed the calls wait for each other, as before
      r = Check.run(%{scenario | bounds: %{max_call_timeouts: 0}})
      assert r.kind == :counterexample, Check.format(r)
    end

    @tag :full
    test "Process.monitor(self()) leaves no monitor behind" do
      r =
        Check.run(%{
          name: "r11_monitor_self",
          files: @files,
          clients: [alice: {Fix.R11.Client, :monitor_self, []}],
          keep_alive: [:alice],
          checks: [:no_leftover_monitors]
        })

      assert r.kind == :pass, Check.format(r)
    end
  end

  describe "windows" do
    @files ["test/fixtures/review11.ex"]

    defp outcomes(fun, extra \\ %{}) do
      r =
        Check.run(
          Map.merge(
            %{
              name: "r11_#{fun}",
              files: @files,
              clients: [c1: {Fix.R11.Client, fun, []}],
              allow_crash: true,
              checks: [:one_outcome]
            },
            extra
          )
        )

      # (a run in which a process is killed is not a "successful" one: the
      # outcomes are what is asked for here)
      assert r.terminals != [], Check.format(r)
      for %{c1: {:ok, outcome}} <- r.terminals, do: outcome
    end

    test "a name is looked up, then its process ends: the monitor says :noproc" do
      seen = outcomes(:lookup_then_monitor)
      assert Enum.sort(seen) == [:gone, :noproc, :normal], inspect(seen)
    end

    @tag :full
    test "async_signals: signals of one process to another arrive in the order they were sent" do
      assert outcomes(:kill_then_ask, %{async_signals: true}) == [false]
      assert outcomes(:two_signals, %{async_signals: true}) == [:first]
      assert outcomes(:kill_then_ask) == [false]
    end
  end
end
