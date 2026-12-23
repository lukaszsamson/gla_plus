defmodule GlaPlus.Step36SpawnTest do
  @moduledoc """
  Processes started during the run: `spawn`, `spawn_link`, `spawn_monitor`
  with a closure or with module, function and arguments, and
  `:proc_lib.spawn_link/3`. Results are compared with runs on the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.Spawn, as: S

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [S, S.Srv]}

  setup_all do
    Loader.compile_file("test/fixtures/spawn.ex")
    :ok
  end

  defp run(name, opts) do
    bounds =
      Map.merge(%{max_mailbox: 4, min_int: 0, max_int: 20}, Map.new(opts[:bounds] || []))

    r =
      Check.run(
        Map.merge(
          %{
            name: "spawn_#{name}",
            files: ["test/fixtures/spawn.ex"],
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
  defp beam(fun) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, fun.()}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
      {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
    end
  end

  defp one(fun, opts \\ []) do
    {r, results} = run(fun, [clients: [c1: {S, fun, opts[:args] || []}]] ++ (opts[:more] || []))
    {r, results}
  end

  # (a started process that ends with an error is a crash like any other:
  # the scenario says which ones it expects)
  for {fun, exits} <- [
        closure: [],
        mfa: [],
        proclib: [],
        linked_trap: [spawned1: :boom],
        monitored: [],
        monitored_error: [spawned1: {:bad, []}],
        nested: []
      ] do
    @tag :full
    test "#{fun}: as on the BEAM" do
      expected = beam(fn -> apply(S, unquote(fun), []) end)
      {r, results} = one(unquote(fun), more: [expect_exit: unquote(exits)])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[expected]]
    end
  end

  test "a linked process that fails takes the one that started it with it" do
    assert beam(&S.linked_crash/0) == {:exit, :boom}
    {r, results} = one(:linked_crash, more: [expect_exit: [c1: :boom, spawned1: :boom]])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[{:exit, :boom}]]
  end

  @tag :full
  test "the one that started a linked process dies: the linked one goes too" do
    # (the monitor is set before or after that: both on the BEAM too)
    assert beam(&S.orphan/0) in [{:kid_down, :gone}, {:kid_down, :noproc}]
    {r, results} = one(:orphan, more: [expect_exit: [spawned1: :gone, spawned2: :gone]])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[kid_down: :gone], [kid_down: :noproc]]
  end

  @tag :full
  test "without expect_exit that is a counterexample" do
    {r, _} = one(:linked_crash)
    assert r.kind == :counterexample, Check.format(r)
    assert Check.format(r) =~ "spawned1"
  end

  @tag :full
  test "two started processes: both orders" do
    assert Enum.sort(beam(&S.race/0)) == [:a, :b]
    {r, results} = one(:race)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[[:a, :b]], [[:b, :a]]]
  end

  @tag :full
  test "a worker per item" do
    assert beam(fn -> S.pmap([1, 2, 3]) end) == [2, 4, 6]
    {r, results} = one(:pmap, args: [[1, 2, 3]])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[[2, 4, 6]]]
  end

  @tag :full
  test "a started process calls a server" do
    {r, results} =
      run("worker_calls",
        servers: [srv: {S.Srv, 7}],
        clients: [c1: {S, :worker_calls, [{:pid, :srv}]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[7]]
  end

  @tag :full
  test "a server answers a call from a process it starts" do
    {:ok, pid} = GenServer.start(S.Srv, 7)
    assert S.Srv.work(pid, 1) == 8

    {r, results} =
      run("srv_work",
        servers: [srv: {S.Srv, 7}],
        clients: [c1: {S.Srv, :work, [{:pid, :srv}, 1]}, c2: {S.Srv, :work, [{:pid, :srv}, 2]}]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[8, 9]]
  end

  test "more processes than the bound: inconclusive, and the bound decides" do
    {r, _} = one(:many, args: [4])
    assert r.kind == :inconclusive, Check.format(r)
    assert r.reason =~ "max_spawns"

    {r, results} = one(:many, args: [4], more: [bounds: [max_spawns: 4]])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[:ok]]
  end

  @tag :full
  test "a program that starts no process has no spare processes" do
    Loader.compile_file("test/fixtures/gs_rest.ex")

    {r, _} =
      run("none",
        files: ["test/fixtures/gs_rest.ex"],
        servers: [s1: {Fix.Rest.Cont, {:pid, :c1}}],
        clients: [c1: {Fix.Rest.Cont, :first_log, [{:pid, :s1}]}]
      )

    assert r.kind == :pass, Check.format(r)
    refute File.read!(Path.join(r.dir, "GlaCode.tla")) =~ "spawned1"
  end
end
