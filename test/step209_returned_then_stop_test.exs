defmodule GlaPlus.Step209ReturnedThenStopTest do
  # A worker of :erpc that had returned before its node stopped has not
  # crashed (test/fixtures/returned_then_stop.ex); each program is run on two
  # real nodes as well.
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, TwoNodes}
  import GlaPlus.ReplayRuns, only: [start_searches: 1, replay_script: 2, elixir: 1]

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000
  @fixture "test/fixtures/returned_then_stop.ex"
  @fix Fix.ReturnedThenStop

  setup_all :start_searches

  setup_all do
    dir = GlaPlus.Fuzz.Race.tmp_dir("gla_returned_then_stop")
    :ok = TwoNodes.compile(dir, [@fixture])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp scenario(left, right, more \\ []) do
    Map.merge(
      %{
        name: "returned_then_stop_#{left}",
        files: [@fixture],
        nodes: [left: [:alice], right: [:bob]],
        clients: [alice: {@fix, left, [{:pid, :bob}]}, bob: {@fix, right, [{:pid, :alice}]}],
        keep_alive: [:alice, :bob],
        checks: [:one_outcome],
        clock: :quiet,
        bounds: %{max_spawns: 3, max_int: 5000}
      },
      Map.new(more)
    )
  end

  defp same(dir, left, right, value) do
    r = Check.run(scenario(left, right))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    expected = {{:ok, value}, {:exit, :"$nodedown"}}
    assert Enum.uniq(for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob})) == [expected]
    assert RealRuns.two(dir, @fix, left, right) == expected
  end

  test "the reason of the worker is its answer, and no crash when its node stops", %{dir: dir} do
    same(dir, :reason, :park, {{true, :return, :yes}, :yes})
  end

  for {left, right, value} <- [
        {:erpc_call, :park, :yes},
        {:erpc_raises, :park, {:error, ArgumentError}},
        {:erpc_throws, :park, {:throw, :ball}},
        {:erpc_exits, :park, {:exit, {:exception, :gone}}},
        {:erpc_multicall, :park, [ok: :yes]},
        {:erpc_request, :park, :yes},
        {:rpc_call, :park, :yes},
        {:rpc_multicall, :park, {[:yes], []}},
        {:rpc_async, :park, :yes},
        {:local_worker, :asks, :yes},
        {:cast, :park, :cast},
        {:task, :supervises, :yes}
      ] do
    @tag :full
    test "#{left}: returned, and then the node stops", %{dir: dir} do
      same(dir, unquote(left), unquote(right), unquote(Macro.escape(value)))
    end
  end

  test "a worker that runs when its node stops: noconnection, as before", %{dir: dir} do
    same(dir, :running, :park, {:error, {:erpc, :noconnection}})
  end

  test "a worker that was killed is a crash, also when its node stops later", %{dir: dir} do
    r = Check.run(scenario(:killed, :park))
    assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)

    assert {{:ok, {:exit, {:signal, :killed}}}, _} = RealRuns.two(dir, @fix, :killed, :park)
  end

  @tag :full
  test "a node that starts again", %{dir: dir} do
    restart = [right: [carol: {@fix, :idle, [:none]}]]
    names = [:alice, :bob, :carol]
    r = Check.run(scenario(:again, :park, restart: restart, keep_alive: names))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert Enum.uniq(for t <- r.terminals, do: t.alice) == [{:ok, {:yes, :yes}}]

    assert RealRuns.two(dir, @fix, :again, :park, restart: [right: :idle]) ==
             {{:ok, {:yes, :yes}}, {:exit, :"$nodedown"}, {:ok, :ok}}
  end

  @tag :full
  test "the replay does not count the worker among the crashes" do
    path = replay_script(__MODULE__, scenario(:crashes, :park))
    {out, 0} = elixir(path)
    assert out =~ "NoCrash is false for what the nodes have: a crash of alice\n"
    assert out =~ ~r/^REPRODUCED/m
  end
end
