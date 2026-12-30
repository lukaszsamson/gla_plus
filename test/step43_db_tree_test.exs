defmodule GlaPlus.Step43DbTreeTest do
  @moduledoc """
  db_connection's pool under its real supervision tree: the pool starts
  its supervisor through `DBConnection.Watcher` and a `DynamicSupervisor`,
  and that supervisor starts the connection process
  (`:gen_statem.start_link/3`) and starts it again when it dies. Nothing
  of that is replaced by the scenario (stubbed are telemetry, the clock,
  unique integers, `Process.info`, process labels and the callback module
  that would talk to a database).

  The restart property: a client kills the connection process while it
  holds the connection; the supervisor starts another one; a checkout
  after that is served. Compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :upstream
  @moduletag :capture_log
  @moduletag timeout: 3_600_000
  @compile {:no_warn_undefined, [Fix.DbTree]}
  @files ["test/fixtures/dbconn.ex", "test/fixtures/dbtree.ex"]

  setup_all do
    ebin = Upstream.ebin(:db_connection)
    Enum.each(@files, &Loader.compile_file/1)
    {:ok, ebin: ebin}
  end

  # a function of Fix.DbTree, or {function, arguments}
  defp clients(funs) do
    funs
    |> Enum.with_index(1)
    |> Enum.map(fn
      {{f, args}, i} -> {:"c#{i}", {Fix.DbTree, f, args}}
      {f, i} -> {:"c#{i}", {Fix.DbTree, f, []}}
    end)
  end

  defp model(name, ebin, funs, opts \\ []) do
    {boot, opts} = Keyword.pop(opts, :boot, :boot)
    # the clock: standing still, or the table a client moves
    {{clock, now}, opts} = Keyword.pop(opts, :clock_stub, {Fix.DbStubs, :monotonic_time})
    st = Fix.DbStubs
    ps = Fix.DbPoolStubs
    clients = clients(funs)

    r =
      Check.run(
        Map.merge(
          %{
            name: "dbtree_#{name}",
            files: @files,
            ebin: [ebin],
            modules: [
              DBConnection.ConnectionPool,
              DBConnection.ConnectionPool.Pool,
              DBConnection.Watcher,
              DBConnection.Connection,
              DBConnection.Backoff,
              DBConnection.Holder,
              DBConnection.Util,
              DBConnection.ConnectionError
            ],
            clients:
              [boot: {Fix.DbTree, boot, [Enum.map(clients, fn {c, _} -> {:pid, c} end)]}] ++
                clients,
            # boot started the tree with start_link: it stays
            keep_alive: [:boot],
            shared_ets: true,
            clock: :quiet,
            stubs: %{
              {:telemetry, :execute, 3} => {st, :telemetry},
              {System, :monotonic_time, 0} => {clock, now},
              {System, :monotonic_time, 1} => {clock, now},
              {:erlang, :monotonic_time, 0} => {clock, now},
              {:erlang, :monotonic_time, 1} => {clock, now},
              {System, :convert_time_unit, 3} => {ps, :convert_time_unit},
              {System, :unique_integer, 0} => {ps, :unique_integer},
              {:erlang, :unique_integer, 0} => {ps, :unique_integer},
              {Process, :info, 2} => {ps, :process_info},
              {DBConnection.Util, :inspect_pid, 1} => {st, :inspect_pid},
              {DBConnection.Util, :set_label, 1} => {ps, :set_label},
              {DBConnection, :register_as_pool, 1} => {ps, :register_as_pool}
            },
            # the pool's and the connection's timers do not fire
            timer_budgets: %{idle: 0},
            bounds: %{
              max_mailbox: 5,
              min_int: -100,
              max_int: 40_000,
              max_timer_fires: 0,
              max_spawns: 8
            },
            props: "scenarios/results_props.tla",
            observe: true,
            timeout: 3000
          },
          Map.new(opts)
        )
      )

    results =
      for obs <- r.terminals || [] do
        for {c, _} <- clients do
          case Value.get(obs, {:mv, "#{c}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", v] -> {:exit, Value.to_elixir(v)}
          end
        end
      end

    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  # the same processes on the BEAM
  defp beam(funs, bootf \\ :boot) do
    me = self()
    pids = for f <- funs, do: spawn(fn -> send(me, {self(), apply(Fix.DbTree, f, [])}) end)

    boot =
      spawn(fn ->
        apply(Fix.DbTree, bootf, [pids])
        receive(do: (:stop -> :ok))
      end)

    results =
      for pid <- pids do
        receive do
          {^pid, v} -> v
        after
          5000 -> :waiting
        end
      end

    # the tree goes down with the process that started it
    ref = Process.monitor(boot)
    Process.exit(boot, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}, 10_000
    wait_gone(DBConnection.Watcher)
    wait_gone(DBConnection.ConnectionPool.Supervisor)
    results
  end

  defp wait_gone(name) do
    if Process.whereis(name) do
      Process.sleep(5)
      wait_gone(name)
    end
  end

  test "the tree starts and a client checks out", %{ebin: ebin} do
    assert beam([:work]) == [{:held, true}]
    {r, results} = model("work", ebin, [:work])
    assert r.kind == :pass, Check.format(r)
    assert results == [[{:held, true}]]
  end

  # The scenarios that step 23 has with a stub for the pool's supervisor,
  # on the tree: the same outcomes.
  test "two clients share the one connection", %{ebin: ebin} do
    {r, results} = model("two", ebin, [:work, :work])
    assert r.kind == :pass, Check.format(r)
    assert results == [[{:held, true}, {:held, true}]]
  end

  test "a disconnect, then the connection again for the next client", %{ebin: ebin} do
    {r, results} = model("break", ebin, [:break, :work])
    assert r.kind == :pass, Check.format(r)
    assert results == [[:disconnected, {:held, true}]]
  end

  describe "a checkout whose deadline has passed (db_connection #357), on the tree" do
    defp deadline(name, ebin) do
      model(name, ebin, [{:hold_past, [5, {:pid, :c2}]}, {:work_by, [5]}],
        boot: :boot_clock,
        clock_stub: {Fix.DbClock, :now},
        props: "scenarios/dbconn_deadline_props.tla",
        invariants: ["NoGrantAfterDeadline"]
      )
    end

    test "it is refused", %{ebin: ebin} do
      {r, results} = deadline("deadline", ebin)
      assert r.kind == :pass, Check.format(r)
      assert [[:held, {:refused, message}]] = results
      assert message =~ "deadline reached while in queue"
    end

    test "before the fix: a named counterexample" do
      {r, _} = deadline("deadline_before_357", Upstream.db_connection_before_357_ebin())
      assert r.kind == :counterexample and r.property == "NoGrantAfterDeadline", Check.format(r)
    end
  end

  # 80,000 states, about 6 minutes
  @tag :slow
  test "the connection is killed while a client holds it: it is started again and serves the next checkout",
       %{ebin: ebin} do
    expected = beam([:kill_then_work])
    assert expected == [{{:killed, true, :ok}, {:held, true}, true}]

    {r, results} =
      model("kill", ebin, [:kill_then_work], expect_exit: [spawned6: :killed])

    assert r.kind == :pass, Check.format(r)
    assert results == [expected]
  end

  # 42,000 states, about 10 minutes
  @tag :slow
  test "the pool dies: the watcher takes its supervisor and the connection down", %{ebin: ebin} do
    # two outcomes, and the BEAM has shown both: the supervisor shuts the
    # connection down, or the connection has found its pool gone first
    outcomes = [
      [{:shutdown, :shutdown, [], true}],
      [{:shutdown, {:shutdown, :no_more_pool}, [], true}]
    ]

    assert beam([:pool_dies], :boot_unlinked) in outcomes

    {r, results} =
      model("pooldies", ebin, [:pool_dies],
        boot: :boot_unlinked,
        expect_exit: [spawned4: :killed],
        bounds: %{
          max_mailbox: 5,
          min_int: -100,
          max_int: 40_000,
          max_timer_fires: 0,
          max_spawns: 12
        }
      )

    assert r.kind == :pass, Check.format(r)
    assert results == outcomes
  end
end
