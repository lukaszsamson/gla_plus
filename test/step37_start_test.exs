defmodule GlaPlus.Step37StartTest do
  @moduledoc """
  GenServers started during the run: `GenServer.start_link/2,3`,
  `GenServer.start/2,3`, `:gen_server.start_link/3`. Results are compared
  with runs on the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch, RealRuns}
  alias GlaPlus.TLC.Value
  alias Fix.Start, as: S

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [S, S.Pool, S.Counter]}

  setup_all do
    Loader.compile_file("test/fixtures/startsrv.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "start",
    files: ["test/fixtures/startsrv.ex"],
    bounds: %{max_mailbox: 4, min_int: 0, max_int: 20}
  }

  defp run(name, opts) do
    bounds =
      Map.merge(@scenario.bounds, Map.new(opts[:bounds] || []))

    r =
      Check.run(
        Map.merge(
          %{
            name: "start_#{name}",
            files: @scenario.files,
            props: "scenarios/results_props.tla",
            observe: true
          },
          opts |> Map.new() |> Map.put(:bounds, bounds)
        )
      )

    clients = Keyword.keys(opts[:clients])

    results =
      for obs <- r.terminals || [] do
        for c <- clients do
          case Value.get(obs, {:mv, "#{c}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", v] -> {:exit, Value.to_elixir(v)}
          end
        end
      end

    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  # what the function ends with on the BEAM, in a process of its own
  defp beam(fun, args \\ []) do
    RealRuns.alone(fn ->
      {pid, ref} = spawn_monitor(fn -> exit({:value, apply(S, fun, args)}) end)

      receive do
        {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
        {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
      end
    end)
  end

  # pids differ between the BEAM and the model
  defp no_pids(term) do
    case term do
      p when is_pid(p) -> :pid
      {:pid, _} -> :pid
      t when is_tuple(t) -> t |> Tuple.to_list() |> Enum.map(&no_pids/1) |> List.to_tuple()
      l when is_list(l) -> Enum.map(l, &no_pids/1)
      other -> other
    end
  end

  cases = [
    {:use_it, [], []},
    {:unlinked, [], []},
    {:erlang_style, [], []},
    {:init_first, [], []},
    {:continued, [], []},
    {:stops, [:no], [spawned1: :no]},
    {:stops, [:normal], []},
    {:stops_start, [:no], [spawned1: :no]},
    {:ignored, [], []},
    {:ignored_linked, [], []},
    {:raises, [], [spawned1: {:bad_init, []}]},
    {:stop_it, [], []},
    {:crash_it, [], [spawned1: :crashed]},
    {:terminated, [], []},
    {:two, [], []},
    {:named, [], []},
    {:erlang_named, [], []},
    {:named_in_init, [], []},
    {:registers, [], []}
  ]

  # Keep the actual arguments and exit expectations for the other starts.
  calls = for {fun, [], []} <- cases, do: fun
  groups = ModelBatch.calls(calls, [:init_first])

  defp started(batches, fun, [], [], group) do
    {r, values} = ModelBatch.run(batches, Map.put(@scenario, :keep_alive, [:c1]), S, group, fun)
    {r, values |> Enum.map(&[&1]) |> Enum.uniq() |> Enum.sort()}
  end

  defp started(_batches, fun, args, exits, _group) do
    run(fun, clients: [c1: {S, fun, args}], expect_exit: exits, keep_alive: [:c1])
  end

  for {fun, args, exits} <- cases do
    if fun not in [:init_first], do: @tag(:full)

    test "#{fun}(#{Enum.map_join(args, ", ", &inspect/1)}): as on the BEAM", %{batches: batches} do
      expected = beam(unquote(fun), unquote(args))

      {r, results} =
        started(
          batches,
          unquote(fun),
          unquote(args),
          unquote(exits),
          unquote(Macro.escape(groups[fun]))
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert no_pids(results) == [[no_pids(expected)]]
    end
  end

  test "a start that fails takes a linked caller that does not trap exits with it" do
    assert beam(:stops_untrapped) == {:exit, :no}

    {r, results} =
      run("untrapped",
        clients: [c1: {S, :stops_untrapped, []}],
        expect_exit: [c1: :no, spawned1: :no]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{:exit, :no}]]
  end

  test "a server starts a worker per key: two clients, same key and different keys" do
    for {k1, k2, workers} <- [{:a, :a, 1}, {:a, :b, 2}] do
      {r, results} =
        run("pool_#{k1}#{k2}",
          servers: [pool: {S.Pool, nil}],
          clients: [
            c1: {S.Pool, :bump, [{:pid, :pool}, k1]},
            c2: {S.Pool, :bump, [{:pid, :pool}, k2]}
          ]
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)

      expected =
        if workers == 1, do: [[1, 2], [2, 1]], else: [[1, 1]]

      assert results == expected
    end
  end

  # ({:via, Registry, _} names are modelled since step 32, for a registry
  # that has been started)
  test "a via name for a registry that is not started is reported as not modelled" do
    {r, _} = run("via", clients: [c1: {S, :via, []}])
    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "registry that is not started"
  end
end
