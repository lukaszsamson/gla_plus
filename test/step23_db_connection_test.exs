defmodule GlaPlus.Step23DbConnectionTest do
  @moduledoc """
  The checkout protocol of db_connection (ee295a7), UNMODIFIED:
  `DBConnection.Ownership.Proxy` and `DBConnection.Holder` from their BEAM
  files, with a one-connection pool written with Holder's pool API, and
  stubs for the clock, for telemetry and for logging helpers
  (test/fixtures/dbconn.ex). The client entry is the real
  `Holder.checkout/3`, redirect branch included.

  The connection is an ETS table that is handed from process to process,
  so the scenario uses shared tables, heirs and timers with asynchronous
  cancellation.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 3_600_000
  @compile {:no_warn_undefined, [Fix.DbClient, Fix.DbPool, Fix.DbStubs]}

  setup_all do
    ebin = Upstream.ebin(:db_connection)
    Loader.compile_file("test/fixtures/dbconn.ex")
    {:ok, ebin: ebin}
  end

  # a client that asks with a deadline the scenario lets pass: the #357
  # property is checked as an invariant of the run
  @deadline [
    props: "scenarios/dbconn_deadline_props.tla",
    invariants: ["NoGrantAfterDeadline"]
  ]

  defp run(name, ebin, clients, opts \\ []) do
    st = Fix.DbStubs

    opts =
      case clients[:c2] do
        {Fix.DbClient, :work_by, [_, deadline]} when deadline != nil ->
          Keyword.merge(opts, @deadline)

        _ ->
          opts
      end

    r =
      Check.run(
        Map.merge(
          %{
            name: "dbconn_#{name}",
            files: ["test/fixtures/dbconn.ex"],
            ebin: [ebin],
            modules: [
              DBConnection.Ownership.Proxy,
              DBConnection.Holder,
              DBConnection.Util,
              DBConnection.ConnectionError
            ],
            servers: [
              pool: {Fix.DbPool, nil},
              proxy:
                {DBConnection.Ownership.Proxy,
                 {{:pid, :own}, {:pid, :pool}, [ownership_timeout: :infinity]}}
            ],
            clients: [own: {Fix.DbClient, :own, []}] ++ clients,
            # the owner of the proxy stays alive
            keep_alive: [:own],
            shared_ets: true,
            stubs: %{
              {:telemetry, :execute, 3} => {st, :telemetry},
              {System, :monotonic_time, 0} => {st, :monotonic_time},
              {System, :monotonic_time, 1} => {st, :monotonic_time},
              {:erlang, :monotonic_time, 0} => {st, :monotonic_time},
              {:erlang, :monotonic_time, 1} => {st, :monotonic_time},
              {DBConnection.Util, :inspect_pid, 1} => {st, :inspect_pid},
              {DBConnection.Ownership.Proxy, :pruned_stacktrace, 1} => {st, :pruned_stacktrace},
              {DBConnection.Ownership.Proxy, :start_poll, 2} => {st, :start_poll}
            },
            bounds: %{max_mailbox: 4, min_int: 0, max_int: 20_000, max_timer_fires: 1},
            props: "scenarios/results_props.tla",
            observe: true,
            timeout: 1200
          },
          Map.new(opts)
        )
      )

    results =
      for obs <- r.terminals || [], not is_list(obs) or not match?([_, _], obs) do
        for {c, _} <- clients do
          case Value.get(obs, {:mv, "#{c}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", reason] -> {:exit, Value.term(reason)}
          end
        end
      end

    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  defp work(timeout), do: {Fix.DbClient, :work, [{:pid, :proxy}, timeout]}
  defp break(timeout), do: {Fix.DbClient, :break, [{:pid, :proxy}, timeout]}

  test "one client checks out, finds the connection usable and checks in", %{ebin: ebin} do
    {r, results} = run("one", ebin, c1: work(:infinity))
    # Holder.done/4 updates the table and gives it away inside one try;
    # since step 16 those are two steps, and the pass is exhaustive again
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{:held, true}]]
  end

  test "two clients: the second waits in the proxy's queue and both get the connection",
       %{ebin: ebin} do
    {r, results} = run("two", ebin, c1: work(:infinity), c2: work(:infinity))
    assert r.kind == :pass, Check.format(r)
    assert results == [[{:held, true}, {:held, true}]]
  end

  test "a deadline never closes the connection under a client without one", %{ebin: ebin} do
    {r, results} = run("deadline", ebin, [c1: work(5), c2: work(:infinity)], allow_crash: true)
    assert r.kind == :pass, Check.format(r)

    # c1 may hold it, lose it to its own deadline, or be refused; c2 holds a
    # usable connection, or exits because the proxy shut down after c1's
    # deadline: with that reason, or because the proxy is gone already
    for [c1, c2] <- results do
      assert c1 in [{:held, true}, {:held, false}, :refused]

      case c2 do
        {:held, true} ->
          :ok

        {:exit, reason} ->
          assert reason =~
                   ~r/^\{(:noproc|\{:shutdown, %\{.*DBConnection\.ConnectionError.*\}\}), \{DBConnection\.Holder, :checkout, \[#PID<proxy>, \[\{:timeout, :infinity\}\]\]\}\}$/s,
                 reason
      end
    end

    assert [{:held, true}, {:held, true}] in results
    assert Enum.any?(results, &match?([{:held, false}, _], &1))
  end

  describe "a deadline timeout that arrives after the client disconnected (#355)" do
    test "is ignored by the current proxy", %{ebin: ebin} do
      {r, results} = run("late", ebin, c1: break(5))
      assert r.kind == :pass, Check.format(r)
      assert results == [[:disconnected], [:refused]]
    end

    test "crashed the proxy before the fix: the checker finds it" do
      {r, _} = run("late_before_355", Upstream.db_connection_before_355_ebin(), c1: break(5))
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "NoCrash"

      text = Check.format(r)
      # cancelled with async: true, the timer still fires ...
      assert text =~ "cancel_timer"
      assert text =~ ~r/\[proxy\] timer:, receives \{:timeout/
      # ... after the proxy has dropped its holder, and no clause matches
      assert text =~ "EXITS with {:function_clause, []}"
    end
  end

  describe "a client that dies while it holds the connection" do
    # the pool's log: every checkout is followed by the connection coming
    # back, one way or another
    defp pool_logs(r) do
      for [_clients, {:rec, %{"m" => {:fun, fields}}}] <- r.terminals, uniq: true do
        {_, log} = Enum.find(fields, fn {key, _} -> key == {:rec, %{"a" => "log"}} end)
        Value.to_elixir(log)
      end
    end

    test "the proxy inherits the table and returns the connection to the pool", %{ebin: ebin} do
      {r, _} =
        run("crash", ebin, [c1: {Fix.DbClient, :crash, [{:pid, :proxy}]}],
          props: "scenarios/dbconn_props.tla",
          expect_exit: [c1: :client_crashed]
        )

      # the client's exit is what the scenario is about; nothing else may crash
      assert r.kind == :pass, Check.format(r)
      assert pool_logs(r) == [[:checkout, :disconnect]]
    end

    test "with a second client: no run leaves the connection out of the pool", %{ebin: ebin} do
      {r, _} =
        run(
          "crash2",
          ebin,
          [c1: {Fix.DbClient, :crash, [{:pid, :proxy}]}, c2: work(:infinity)],
          props: "scenarios/dbconn_props.tla",
          expect_exit: [c1: :client_crashed],
          # the proxy shuts down when its client dies, and a c2 that asks
          # after that exits with :noproc
          allow_crash: true
        )

      assert r.kind == :pass, Check.format(r)
      logs = pool_logs(r)
      assert logs != []

      for log <- logs do
        assert Enum.count(log, &(&1 == :checkout)) ==
                 Enum.count(log, &(&1 in [:checkin, :disconnect, :stop, :inherited])),
               "the pool saw #{inspect(log)}"
      end
    end
  end

  test "the owner exits during the handover: the client crashes with badarg", %{ebin: ebin} do
    # The proxy gives the table to the client, learns that its owner is
    # gone and deletes the table; the client then takes the transfer
    # message and calls :ets.update_element/3 outside any try. Reproduced
    # on the BEAM with a forced schedule (docs/upstream_repro/db_connection).
    {r, _} =
      run("owner_exits", ebin, [c1: work(:infinity)],
        keep_alive: [],
        allow_crash: true,
        props: "scenarios/dbconn_props.tla",
        invariants: ["NoBadarg"]
      )

    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "NoBadarg"
    text = Check.format(r)
    assert text =~ ~r/\[proxy\] handle_info\(\{:DOWN/
    assert text =~ ~r/\[c1 +\] receive takes \{:"ETS-TRANSFER"/
    assert text =~ ~r/\[c1 +\] EXITS with \{:badarg, \[\]\}/
  end

  test "with the update protected like the lookup after it, no client gets badarg" do
    {r, _} =
      run(
        "owner_exits_protected",
        Upstream.db_connection_checkout_protected_ebin(),
        [c1: work(:infinity)],
        keep_alive: [],
        allow_crash: true,
        props: "scenarios/dbconn_props.tla",
        invariants: ["NoBadarg"]
      )

    assert r.kind == :pass, Check.format(r)
  end

  test "a checkout queued behind a client that disconnects is never served", %{ebin: ebin} do
    # With the queue poll stubbed out the queued client waits for good: the
    # proxy is left without a holder, with the old client still recorded
    # and the request still queued. On the BEAM the next poll drops the
    # request with an error about one second later, while a new request is
    # served at once (docs/upstream_repro/db_connection).
    {r, _} = run("queued", ebin, c1: break(:infinity), c2: work(:infinity))
    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "Deadlock"
    assert Check.format(r) =~ ~r/\[c2 +\] waits in receive/
  end

  test "with the queue looked at after a disconnect, the queued client is served" do
    {r, results} =
      run("queued_requeue", Upstream.db_connection_requeue_after_disconnect_ebin(),
        c1: break(:infinity),
        c2: work(:infinity)
      )

    assert r.kind == :pass, Check.format(r)
    assert results == [[:disconnected, {:held, true}]]
  end

  describe "a checkout whose deadline has passed (#357)" do
    # c1 holds the connection while the clock passes c2's deadline; only
    # then does c2 ask. Whether c2 is queued behind c1 or comes after the
    # checkin, its deadline is behind it when the connection reaches it.
    defp past_deadline(name, ebin) do
      st = Fix.DbStubs
      clock = Fix.DbClock

      run(
        name,
        ebin,
        [
          c1: {Fix.DbClient, :hold_past, [{:pid, :proxy}, 5, {:pid, :c2}]},
          c2: {Fix.DbClient, :work_by, [{:pid, :proxy}, 5]}
        ],
        clients: [
          own: {clock, :start, [[{:pid, :c1}]]},
          c1: {Fix.DbClient, :hold_past, [{:pid, :proxy}, 5, {:pid, :c2}]},
          c2: {Fix.DbClient, :work_by, [{:pid, :proxy}, 5]}
        ],
        stubs: %{
          {:telemetry, :execute, 3} => {st, :telemetry},
          {System, :monotonic_time, 0} => {clock, :now},
          {System, :monotonic_time, 1} => {clock, :now},
          {:erlang, :monotonic_time, 0} => {clock, :now},
          {:erlang, :monotonic_time, 1} => {clock, :now},
          {DBConnection.Util, :inspect_pid, 1} => {st, :inspect_pid},
          {DBConnection.Ownership.Proxy, :pruned_stacktrace, 1} => {st, :pruned_stacktrace},
          {DBConnection.Ownership.Proxy, :start_poll, 2} => {st, :start_poll}
        },
        # (the time a request has left can be negative here)
        bounds: %{max_mailbox: 4, min_int: -100, max_int: 20_000, max_timer_fires: 1}
      )
    end

    test "is refused", %{ebin: ebin} do
      {r, results} = past_deadline("past_deadline", ebin)
      assert r.kind == :pass, Check.format(r)

      assert [[:held, {:refused, message}]] = results
      assert message =~ "deadline reached while in queue"
    end

    test "on the code before the fix it gets the connection" do
      {r, results} =
        past_deadline("past_deadline_before_357", Upstream.db_connection_before_357_ebin())

      # a named violation with the steps that lead to it
      assert r.kind == :counterexample and r.property == "NoGrantAfterDeadline", Check.format(r)
      assert Check.format(r) =~ "ETS-TRANSFER"
      # (c2 is refused only when the deadline timer fires at the proxy first)
      assert [[:held, :held], [:held, {:refused, message}]] = results
      assert message =~ "deadline reached while in queue"
    end
  end

  describe "the real ConnectionPool" do
    # DBConnection.ConnectionPool unmodified, with one connection. Stubbed:
    # the supervisor that starts connections and the connection process
    # itself (Fix.DbConnProc connects and reconnects), the clock, unique
    # integers, Process.info. Its two periodic timers (queue poll, idle
    # ping) are held at zero: they never fire in these runs.
    defp pooled(name, ebin, clients, clock \\ Fix.DbStubs, clock_fun \\ :monotonic_time) do
      st = Fix.DbStubs
      ps = Fix.DbPoolStubs

      run(name, ebin, Keyword.delete(clients, :own),
        modules: [
          DBConnection.ConnectionPool,
          DBConnection.Holder,
          DBConnection.Util,
          DBConnection.ConnectionError
        ],
        servers: [
          dbc: {Fix.DbConnProc, nil},
          pool: {DBConnection.ConnectionPool, {Fix.DbConn, [conn: {:pid, :dbc}]}}
        ],
        clients: clients,
        keep_alive: Keyword.keys(Keyword.take(clients, [:own])),
        stubs: %{
          {:telemetry, :execute, 3} => {st, :telemetry},
          {System, :monotonic_time, 0} => {clock, clock_fun},
          {System, :monotonic_time, 1} => {clock, clock_fun},
          {:erlang, :monotonic_time, 0} => {clock, clock_fun},
          {:erlang, :monotonic_time, 1} => {clock, clock_fun},
          {System, :convert_time_unit, 3} => {ps, :convert_time_unit},
          {System, :unique_integer, 0} => {ps, :unique_integer},
          {Process, :info, 2} => {ps, :process_info},
          {:erlang, :unique_integer, 0} => {ps, :unique_integer},
          {:erlang, :process_info, 2} => {ps, :process_info},
          {DBConnection.Util, :inspect_pid, 1} => {st, :inspect_pid},
          {DBConnection, :register_as_pool, 1} => {ps, :register_as_pool},
          {DBConnection.ConnectionPool.Pool, :start_supervised, 3} => {ps, :start_supervised},
          {DBConnection.ConnectionPool.Pool, :stop_supervised, 1} => {ps, :stop_supervised},
          {DBConnection.Connection, :disconnect, 3} => {ps, :reconnect},
          {DBConnection.Connection, :stop, 3} => {ps, :reconnect},
          {DBConnection.Connection, :ping, 2} => {ps, :reconnect}
        },
        timer_budgets: %{"connection_pool.ex:409" => 0, "connection_pool.ex:415" => 0},
        bounds: %{max_mailbox: 4, min_int: -100, max_int: 20_000, max_timer_fires: 1}
      )
    end

    defp pwork(timeout), do: {Fix.DbClient, :work, [{:pid, :pool}, timeout]}

    test "one client", %{ebin: ebin} do
      {r, results} = pooled("pool_one", ebin, c1: pwork(:infinity))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[{:held, true}]]
    end

    test "two clients: the second waits in the pool's queue", %{ebin: ebin} do
      {r, results} = pooled("pool_two", ebin, c1: pwork(:infinity), c2: pwork(:infinity))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[{:held, true}, {:held, true}]]
    end

    test "a checkout whose deadline has passed is refused (#357)", %{ebin: ebin} do
      {r, results} =
        pooled(
          "pool_past_deadline",
          ebin,
          [
            own: {Fix.DbClock, :start, [[{:pid, :c1}]]},
            c1: {Fix.DbClient, :hold_past, [{:pid, :pool}, 5, {:pid, :c2}]},
            c2: {Fix.DbClient, :work_by, [{:pid, :pool}, 5]}
          ],
          Fix.DbClock,
          :now
        )

      assert r.kind == :pass, Check.format(r)
      assert [[:held, {:refused, message}]] = results
      assert message =~ "deadline reached while in queue"
    end

    test "on the code before the fix it gets the connection" do
      {r, results} =
        pooled(
          "pool_past_deadline_before_357",
          Upstream.db_connection_before_357_ebin(),
          [
            own: {Fix.DbClock, :start, [[{:pid, :c1}]]},
            c1: {Fix.DbClient, :hold_past, [{:pid, :pool}, 5, {:pid, :c2}]},
            c2: {Fix.DbClient, :work_by, [{:pid, :pool}, 5]}
          ],
          Fix.DbClock,
          :now
        )

      assert r.kind == :counterexample and r.property == "NoGrantAfterDeadline", Check.format(r)
      assert [:held, :held] in results
    end
  end

  describe "the real ConnectionPool with the clock" do
    # Time is the scenario's clock; the pool's queue poll may fire once
    # (at 2000), the idle ping is held at zero. c1 holds the connection
    # until 1600; c2 is queued behind it with the deadline 1500.
    defp timed(name, ebin, clock, opts \\ []) do
      st = Fix.DbStubs
      ps = Fix.DbPoolStubs

      clients =
        opts[:clients] ||
          [
            c1: {Fix.DbClient, :hold_until, [{:pid, :pool}, 1600, {:pid, :c2}]},
            c2: {Fix.DbClient, :work_by, [{:pid, :pool}, 1500]}
          ]

      run(name, ebin, clients,
        modules: [
          DBConnection.ConnectionPool,
          DBConnection.Holder,
          DBConnection.Util,
          DBConnection.ConnectionError
        ],
        servers: [
          dbc: {Fix.DbConnProc, nil},
          pool: {DBConnection.ConnectionPool, {Fix.DbConn, [conn: {:pid, :dbc}]}}
        ],
        clients: clients,
        keep_alive: [],
        clock: clock,
        stubs: %{
          {:telemetry, :execute, 3} => {st, :telemetry},
          {System, :unique_integer, 0} => {ps, :unique_integer},
          {:erlang, :unique_integer, 0} => {ps, :unique_integer},
          {Process, :info, 2} => {ps, :process_info},
          {:erlang, :process_info, 2} => {ps, :process_info},
          {DBConnection.Util, :inspect_pid, 1} => {st, :inspect_pid},
          {DBConnection, :register_as_pool, 1} => {ps, :register_as_pool},
          {DBConnection.ConnectionPool.Pool, :start_supervised, 3} => {ps, :start_supervised},
          {DBConnection.ConnectionPool.Pool, :stop_supervised, 1} => {ps, :stop_supervised},
          {DBConnection.Connection, :disconnect, 3} => {ps, :reconnect},
          {DBConnection.Connection, :stop, 3} => {ps, :reconnect},
          {DBConnection.Connection, :ping, 2} => {ps, :reconnect}
        },
        timer_budgets:
          opts[:timer_budgets] || %{"connection_pool.ex:409" => 1, "connection_pool.ex:415" => 0},
        bounds: %{max_mailbox: 4, min_int: -3000, max_int: 20_000, max_timer_fires: 2}
      )
    end

    # c1 holds the connection through two polls of the queue (at 2000 and
    # 4000); c2 waits behind it all that time, without a deadline.
    test "a request that waits through two polls is dropped from the queue", %{ebin: ebin} do
      {r, results} =
        timed("timed_drop", ebin, :quiet,
          clients: [
            c1: {Fix.DbClient, :hold_until, [{:pid, :pool}, 4500, {:pid, :c2}]},
            c2: {Fix.DbClient, :work_by, [{:pid, :pool}, nil]}
          ],
          timer_budgets: %{"connection_pool.ex:409" => 2, "connection_pool.ex:415" => 0}
        )

      assert r.kind == :pass, Check.format(r)
      assert [[:held, {:refused, message}]] = results
      assert message =~ "request was dropped from queue after 4000ms"
      # the message is the library's own, line breaks included
      assert message =~ "fast enough. You can address this by:\n\n  1. Ensuring"
    end

    test "code takes no time: the late checkout is refused", %{ebin: ebin} do
      {r, results} = timed("timed_quiet", ebin, :quiet)
      assert r.kind == :pass, Check.format(r)
      assert [[:held, {:refused, message}]] = results
      assert message =~ "deadline reached while in queue"
    end

    test "code takes no time, before the fix: it gets the connection" do
      {r, results} =
        timed("timed_quiet_before_357", Upstream.db_connection_before_357_ebin(), :quiet)

      assert r.kind == :counterexample and r.property == "NoGrantAfterDeadline", Check.format(r)
      assert [:held, :held] in results
    end

    # 1.76 million states, about 14 minutes
    @tag :slow
    test "time may pass at any moment: the late checkout is refused", %{ebin: ebin} do
      {r, results} = timed("timed_any", ebin, true)
      assert r.kind == :pass, Check.format(r)
      assert [[:held, {:refused, message}]] = results
      assert message =~ "deadline reached while in queue"
    end
  end

  describe "ConnectionPool with the real DBConnection.Connection" do
    # The pool and the connection process (a gen_statem) are the library's.
    # Stubbed now: the supervisor that starts the connection (a message to
    # the process that waits to be it), telemetry, unique integers,
    # Process.info, Util.set_label, the clock (it stands still), and the
    # callback module that would talk to a database.
    defp real(name, ebin, clients, opts \\ []) do
      st = Fix.DbStubs
      ps = Fix.DbPoolStubs
      # the clock: standing still, or the table a client moves
      {clock, now} = opts[:clock] || {st, :monotonic_time}
      opts = Keyword.delete(opts, :clock)

      run(
        name,
        ebin,
        clients,
        Keyword.merge(
          [
            modules: [
              DBConnection.ConnectionPool,
              DBConnection.Connection,
              DBConnection.Backoff,
              DBConnection.Holder,
              DBConnection.Util,
              DBConnection.ConnectionError
            ],
            servers: [
              pool: {DBConnection.ConnectionPool, {Fix.DbConn, [conn: {:pid, :dbc}]}}
            ],
            statems: [dbc: {Fix.DbConnStatem, [backoff_type: :exp]}],
            clients: clients,
            keep_alive: Keyword.keys(Keyword.take(clients, [:own])),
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
              {:erlang, :process_info, 2} => {ps, :process_info},
              {DBConnection.Util, :inspect_pid, 1} => {st, :inspect_pid},
              {DBConnection.Util, :set_label, 1} => {ps, :set_label},
              {DBConnection, :register_as_pool, 1} => {ps, :register_as_pool},
              {DBConnection.ConnectionPool.Pool, :start_supervised, 3} => {ps, :start_supervised},
              {DBConnection.ConnectionPool.Pool, :stop_supervised, 1} => {ps, :stop_supervised}
            },
            timer_budgets: %{"connection_pool.ex:409" => 0, "connection_pool.ex:415" => 0},
            bounds: %{max_mailbox: 4, min_int: -100, max_int: 40_000, max_timer_fires: 1}
          ],
          opts
        )
      )
    end

    test "one client", %{ebin: ebin} do
      {r, results} = real("real_one", ebin, c1: pwork(:infinity))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[{:held, true}]]
    end

    test "two clients", %{ebin: ebin} do
      {r, results} = real("real_two", ebin, c1: pwork(:infinity), c2: pwork(:infinity))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[{:held, true}, {:held, true}]]
    end

    # c1 disconnects: the pool tells the connection process, which
    # disconnects, connects again and gives the pool a new holder
    test "a disconnect, then the connection again for the next client", %{ebin: ebin} do
      {r, results} =
        real("real_break", ebin,
          c1: {Fix.DbClient, :break, [{:pid, :pool}, :infinity]},
          c2: pwork(:infinity)
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[:disconnected, {:held, true}]]
    end

    # #357 once more, now with nothing of the pool or the connection replaced
    defp real_deadline(name, ebin) do
      real(
        name,
        ebin,
        [
          own: {Fix.DbClock, :start, [[{:pid, :c1}]]},
          c1: {Fix.DbClient, :hold_past, [{:pid, :pool}, 5, {:pid, :c2}]},
          c2: {Fix.DbClient, :work_by, [{:pid, :pool}, 5]}
        ],
        clock: {Fix.DbClock, :now}
      )
    end

    test "a checkout whose deadline has passed is refused", %{ebin: ebin} do
      {r, results} = real_deadline("real_past_deadline", ebin)
      assert r.kind == :pass, Check.format(r)
      assert [[:owner, :held, {:refused, message}]] = results
      assert message =~ "deadline reached while in queue"
    end

    test "before the fix: a named counterexample" do
      {r, _} =
        real_deadline("real_past_deadline_before_357", Upstream.db_connection_before_357_ebin())

      assert r.kind == :counterexample and r.property == "NoGrantAfterDeadline", Check.format(r)
    end
  end
end
