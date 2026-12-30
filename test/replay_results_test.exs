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

  @tag :full
  test "a kept client killed after returning ends with the exit" do
    scenario = %{
      name: "replay_kept_client",
      clock: :quiet,
      files: @files,
      clients: [
        alice: {@fix, :ready, [{:pid, :bob}]},
        bob: {@fix, :stop, [{:pid, :alice}, :kill]},
        carol: {@fix, :value, [:alive]}
      ],
      keep_alive: [:alice, :carol],
      expect_exit: [alice: :killed],
      finally: [{@fix, :never, []}]
    }

    {result, scenario} = replay_case(__MODULE__, scenario)

    assert Enum.any?(result.trace, &(&1.proc == "alice" and &1.text =~ "returns :returned")),
           GlaPlus.Check.format(result)

    path = Path.join(result.dir, "kept.exs")

    File.write!(
      path,
      Replay.script(result, scenario,
        alice: {:exit, :killed},
        bob: {:ok, true},
        carol: {:ok, :alive}
      )
    )

    assert reproduced(path) =~ "alice: {:exit, :killed}"

    File.write!(path, Replay.script(result, scenario, alice: {:ok, :returned}))
    assert not_reproduced(path) =~ "alice: {:exit, :killed}"
  end

  # Replay independent results together to pay for TLC and the peers
  # just once. The individual NoCrash verdicts are checked below.
  test "returned and raised values, including the kernel's marker atoms" do
    out =
      replay_script(__MODULE__, %{
        name: "replay_results",
        files: @files,
        nodes: [left: [:alice, :bob], right: [:carol, :dan, :eve]],
        clients: [
          alice: {@fix, :value, [:"$none"]},
          bob: {@fix, :fail, [:"$none"]},
          carol: {@fix, :fail, [:"$unborn"]},
          dan: {@fix, :uncaught, []},
          eve: {@fix, :rescued, []}
        ],
        expect_exit: [bob: :"$none", carol: :"$unborn", dan: {:badarg, []}],
        finally: [{@fix, :never, []}],
        bounds: %{max_spawns: 0}
      })
      |> reproduced()

    assert out =~ ~s(alice: {:ok, :"$none"})
    assert out =~ ~s(bob: {:exit, :"$none"})
    assert out =~ ~s(carol: {:exit, :"$unborn"})
    assert out =~ "dan: {:exit, {:badarg, []}}"
    assert out =~ "eve: {:ok, :badarg}"
  end

  defp calls do
    replay_script(__MODULE__, %{
      name: "replay_results_calls",
      files: @files,
      nodes: [left: [:alice], right: [:bob]],
      clients: [alice: {@fix, :calls, [{:pid, :bob}]}, bob: {@fix, :value, [:done]}],
      finally: [{@fix, :never, []}],
      bounds: %{max_spawns: 0}
    })
  end

  test "caught pg and global errors let the caller reach its next effect" do
    assert reproduced(calls()) =~ "alice: {:ok, :caught}"
  end

  @tag :full
  test "a different exception or an unexpected valid registration fails the step" do
    path = calls()

    changed =
      change_step(
        path,
        "wrong.exs",
        ~r/pg_groups/,
        "raises: {:error, :badarg}",
        "raises: {:exit, :badarg}"
      )

    could_not(changed, ~r/pg_groups raised .*error.*badarg.*exit.*badarg/)

    dir = changed_program(path, hd(@files), ":test, :bad_pid", ":test, self()")
    could_not(path, ~r/about to do gn_register .*not send/, dir)
  end

  for {name, fun, args, reason} <- [
        {:none, :fail, [:"$none"], :"$none"},
        {:unborn, :fail, [:"$unborn"], :"$unborn"},
        {:uncaught, :uncaught, [], {:badarg, []}},
        {:no_scope, :no_scope, [], {:badarg, []}}
      ] do
    @tag :full
    test "NoCrash reproduces the exit of #{name}" do
      path =
        replay_script(__MODULE__, %{
          name: "replay_results_exit_#{unquote(name)}",
          files: @files,
          nodes: [left: [:alice], right: [:bob]],
          clients: [alice: {@fix, unquote(fun), unquote(args)}, bob: {@fix, :value, [:done]}],
          bounds: %{max_spawns: 0}
        })

      out = reproduced(path)
      assert out =~ "alice: {:exit, #{inspect(unquote(Macro.escape(reason)))}}"
      assert out =~ "NoCrash is false for what the nodes have: a crash of alice"
    end
  end
end
