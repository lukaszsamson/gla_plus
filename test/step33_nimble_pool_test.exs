defmodule GlaPlus.Step33NimblePoolTest do
  @moduledoc """
  NimblePool 1.1.0, unmodified, with one worker: the third protocol after
  Phoenix.Tracker and db_connection, from a different project. Clients go
  through the public `NimblePool.checkout!/4`.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :upstream
  @moduletag :capture_log
  @moduletag timeout: 1_800_000
  @compile {:no_warn_undefined, [Fix.NpClient, Fix.NpWorker, NimblePool]}

  setup_all do
    ebin = Upstream.ebin(:nimble_pool)
    Loader.compile_file("test/fixtures/npool.ex")
    {:ok, ebin: ebin}
  end

  defp run(name, ebin, clients, opts \\ []) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "npool_#{name}",
            files: ["test/fixtures/npool.ex"],
            ebin: [ebin],
            modules: [NimblePool],
            servers: [
              # {worker, arg, pool_size, lazy, worker_idle_timeout, max_idle_pings}
              pool: {NimblePool, {Fix.NpWorker, :pool_state, 1, false, nil, -1}}
            ],
            clients: clients,
            bounds: %{max_mailbox: 4, min_int: -1, max_int: 20, max_timer_fires: 0},
            props: "scenarios/results_props.tla",
            observe: true
          },
          Map.new(opts)
        )
      )

    results =
      for obs <- r.terminals || [] do
        for {c, _} <- clients do
          case Value.get(obs, {:mv, "#{c}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", reason] -> {:exit, Value.to_elixir(reason)}
          end
        end
      end

    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  test "on the BEAM: the same worker and clients against a real pool" do
    {:ok, pool} = NimblePool.start_link(worker: {Fix.NpWorker, :pool_state}, pool_size: 1)
    assert Fix.NpClient.use(pool) == {:used, :worker}
    assert catch_exit(Fix.NpClient.use_and_fail(pool)) == :client_failed
    assert Fix.NpClient.use(pool) == {:used, :worker}

    # a client killed while it waits behind another one
    me = self()
    holder = spawn(fn -> send(me, {:c1, Fix.NpClient.use_and_tell(pool, me)}) end)
    assert_receive :held, 10_000
    waiting = spawn(fn -> Fix.NpClient.use(pool) end)
    Process.exit(waiting, :kill)
    assert_receive {:c1, {:used, :worker}}, 10_000
    assert Fix.NpClient.use(pool) == {:used, :worker}
    assert Process.alive?(holder) == false
  end

  test "one client checks the worker out and in", %{ebin: ebin} do
    {r, results} = run("one", ebin, c1: {Fix.NpClient, :use, [{:pid, :pool}]})
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{:used, :worker}]]
  end

  test "two clients share the one worker", %{ebin: ebin} do
    {r, results} =
      run("two", ebin,
        c1: {Fix.NpClient, :use, [{:pid, :pool}]},
        c2: {Fix.NpClient, :use, [{:pid, :pool}]}
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{:used, :worker}, {:used, :worker}]]
  end

  test "a client whose function fails: the next client still gets a worker", %{ebin: ebin} do
    {r, results} =
      run(
        "fail",
        ebin,
        [
          c1: {Fix.NpClient, :use_and_fail, [{:pid, :pool}]},
          c2: {Fix.NpClient, :use, [{:pid, :pool}]}
        ],
        expect_exit: [c1: :client_failed]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{:exit, :client_failed}, {:used, :worker}]]
  end

  # c1 holds the worker; c2 asks for it and is killed at any moment: while
  # its request is queued, just as the worker is handed to it, while it
  # holds the worker, or after it is done. c3 asks at any moment too.
  # Whatever happens to c2, c1 and c3 get the worker and nobody waits
  # forever (the check for deadlocks).
  test "a queued client is killed while the worker becomes available", %{ebin: ebin} do
    {r, results} =
      run(
        "killed",
        ebin,
        [
          c1: {Fix.NpClient, :use_and_tell, [{:pid, :pool}, {:pid, :c2}]},
          c2: {Fix.NpClient, :ask_and_die, [{:pid, :pool}, {:pid, :c4}]},
          c3: {Fix.NpClient, :use, [{:pid, :pool}]},
          c4: {Fix.NpClient, :kill, []}
        ],
        expect_exit: [c2: :killed],
        bounds: %{max_mailbox: 6, min_int: -1, max_int: 20, max_timer_fires: 0}
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)

    for [c1, c2, c3, c4] <- results do
      assert c1 == {:used, :worker}
      assert c3 == {:used, :worker}
      assert c2 in [{:used, :worker}, {:exit, :killed}]
      assert c4 == :killed
    end

    # both fates of c2 are explored
    assert Enum.map(results, &Enum.at(&1, 1)) |> Enum.uniq() |> Enum.sort() ==
             [{:exit, :killed}, {:used, :worker}]
  end

  # the same scenario on a pool that ignores the death of a client: the
  # worker goes to the dead client and the others wait forever
  test "a pool that ignores a client's death: the checker finds the lost worker" do
    {r, _} =
      run(
        "killed_mutant",
        Upstream.nimble_pool_ignores_down_ebin(),
        [
          c1: {Fix.NpClient, :use_and_tell, [{:pid, :pool}, {:pid, :c2}]},
          c2: {Fix.NpClient, :ask_and_die, [{:pid, :pool}, {:pid, :c4}]},
          c3: {Fix.NpClient, :use, [{:pid, :pool}]},
          c4: {Fix.NpClient, :kill, []}
        ],
        expect_exit: [c2: :killed],
        bounds: %{max_mailbox: 6, min_int: -1, max_int: 20, max_timer_fires: 0}
      )

    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "Deadlock"
    assert Check.format(r) =~ "killed by an exit signal"
  end
end
