defmodule GlaPlus.Step23DbConnectionTest do
  @moduledoc """
  The checkout protocol of db_connection (6599057), UNMODIFIED:
  `DBConnection.Ownership.Proxy` and `DBConnection.Holder` from their BEAM
  files, with a one-connection pool written with Holder's pool API, and
  stubs for the clock, for logging helpers and for the recursive entry
  `Holder.checkout/3` (test/fixtures/dbconn.ex).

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

  defp run(name, ebin, clients, opts \\ []) do
    st = Fix.DbStubs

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
              {DBConnection.Holder, :checkout, 3} => {st, :checkout},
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
      for obs <- r.terminals || [] do
        for {c, _} <- clients do
          case Value.get(obs, {:mv, "#{c}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", _] -> :exit
          end
        end
      end

    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  defp work(timeout), do: {Fix.DbClient, :work, [{:pid, :proxy}, timeout]}
  defp break(timeout), do: {Fix.DbClient, :break, [{:pid, :proxy}, timeout]}

  test "one client checks out, finds the connection usable and checks in", %{ebin: ebin} do
    {r, results} = run("one", ebin, c1: work(:infinity))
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
    # usable connection, or exits because the proxy shut down
    for [c1, c2] <- results do
      assert c1 in [{:held, true}, {:held, false}, :refused]
      assert c2 in [{:held, true}, :exit]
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
      assert text =~ "EXITS with :function_clause"
    end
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
end
