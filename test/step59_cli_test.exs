defmodule GlaPlus.Step59CliTest do
  @moduledoc """
  `mix gla.check`: its exit status, `--exhaustive`, and `--replay` with
  the scenario's own expectation.
  """
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO

  @moduletag :tlc
  @moduletag timeout: 300_000

  # the exit status the task ends with (0 when it returns)
  defp check(args) do
    Mix.shell(Mix.Shell.IO)

    output =
      capture_io(fn ->
        status =
          try do
            Mix.Tasks.Gla.Check.run(args)
            0
          catch
            :exit, {:shutdown, n} -> n
          end

        send(self(), {:status, status})
      end)

    assert_received {:status, status}
    {status, output}
  end

  test "a pass is 0, a counterexample 1" do
    assert {0, out} = check(["examples/counter/repaired.exs"])
    assert out =~ "PASS"
    assert {1, out} = check(["examples/counter/lost_update.exs"])
    assert out =~ "COUNTEREXAMPLE  NoLostIncrement"
  end

  @tag :full
  test "a pass that is not exhaustive is 0, and 2 with --exhaustive" do
    assert {0, out} = check(["test/fixtures/pending_timer.exs"])
    assert out =~ "PASS" and out =~ "not exhaustive"
    assert {2, out} = check(["test/fixtures/pending_timer.exs", "--exhaustive"])
    assert out =~ "this pass is not exhaustive and does not count"
    # an exhaustive pass still counts
    assert {0, _} = check(["examples/counter/repaired.exs", "--exhaustive"])
  end

  test "--replay: the example's schedule on the BEAM shows the lost increment" do
    assert {1, out} = check(["examples/counter/lost_update.exs", "--replay"])
    assert out =~ "replay: elixir _gla/runs/example_lost_update/replay.exs"

    {text, status} =
      System.cmd("elixir", ["_gla/runs/example_lost_update/replay.exs"], stderr_to_stdout: true)

    # both clients return :ok, as in the repaired program: the witness is
    # the counter
    assert text =~ "alice: {:ok, :ok}" and text =~ "bob: {:ok, :ok}"
    assert text =~ "counter: state 1"
    assert text =~ "REPRODUCED" and not (text =~ "NOT REPRODUCED")
    assert status == 0
  end

  test "the manifest of a run says whether it was exhaustive, and what was assumed" do
    assert {0, _} = check(["test/fixtures/pending_timer.exs"])
    manifest = "_gla/runs/cli_pending_timer/manifest.json" |> File.read!() |> :json.decode()
    assert manifest["result"] == "pass"
    assert manifest["exhaustive"] == false
    assert is_list(manifest["assumptions"])
    assert manifest["bounds"]["max_timer_fires"] == 0
  end
end
