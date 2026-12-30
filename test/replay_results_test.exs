defmodule GlaPlus.ReplayResultsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Replay
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: timeout(120_000)
  @fix Fix.ReplayResults
  @files ["test/fixtures/replay_results.ex"]

  setup_all :start_searches

  test "a missing child cannot satisfy a waiting expectation" do
    scenario = %{name: "missing_child", files: @files, clients: [alice: {@fix, :fail, [:boom]}]}
    {result, scenario} = replay_case(__MODULE__, scenario)
    path = Path.join(result.dir, "replay.exs")
    File.write!(path, Replay.script(result, scenario, spawned1: :waiting))
    assert not_reproduced(path) =~ "alice: {:exit, :boom}"
  end

  defp script(name, fun, args, finally \\ []) do
    replay_script(__MODULE__, %{
      name: "replay_results_#{name}",
      files: @files,
      nodes: [left: [:alice], right: [:bob]],
      clients: [alice: {@fix, fun, args}, bob: {@fix, :value, [:done]}],
      finally: finally
    })
  end

  test "a returned sentinel atom is a completed result" do
    path = script("none", :value, [:"$none"], [{@fix, :never, []}])
    assert reproduced(path) =~ ~s(alice: {:ok, :"$none"})
  end

  for {name, reason} <- [none: :"$none", unborn: :"$unborn"] do
    test "an exit with #{inspect(reason)} is a crash" do
      reason = unquote(reason)
      path = script("exit_#{unquote(name)}", :fail, [reason])
      assert reproduced(path) =~ "alice: {:exit, #{inspect(reason)}}"
    end
  end

  test "an uncaught effect can end the process in the same step" do
    path = script("uncaught", :uncaught, [])
    assert reproduced(path) =~ "alice: {:exit, {:badarg, []}}"
  end

  test "a rescued effect stops before the next effect" do
    path = script("rescued", :rescued, [], [{@fix, :never, []}])
    assert reproduced(path) =~ "alice: {:ok, :badarg}"
  end
end
