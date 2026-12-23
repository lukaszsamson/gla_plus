defmodule GlaPlus.Step0HandModelTest do
  @moduledoc """
  Step 0: the hand-written reference models of the counter, run through
  the real kernel with TLC. No compiler involved.
  """
  use ExUnit.Case, async: false
  @moduletag :tlc
  @moduletag timeout: 300_000

  alias GlaPlus.{RunDir, TLC}
  alias GlaPlus.TLC.Output

  @constants [srv: "srv", ca: "ca", cb: "cb"] ++ RunDir.bound_constants()
  @bounds %{min_int: 0, max_int: 2, max_mailbox: 2}
  @generic ["GlaNoHalt", "NoCrash", "NoWaitCycle", "GlaTerminalProbe"]

  defp run(model, invariants) do
    dir =
      RunDir.prepare(
        "hand_" <> model,
        ["scenarios/counter_props.tla", "test/hand_models/#{model}/GlaCode.tla"],
        %{
          "MC.tla" => RunDir.root("counter_props", true, @bounds),
          "MC.cfg" => RunDir.cfg(@constants, invariants)
        }
      )

    {:finished, out} = TLC.run(dir)
    Output.parse(out)
  end

  test "term encoding survives TLC's own comparisons" do
    dir = RunDir.prepare("term_test", [], %{})

    root =
      "test/tla/GlaTermTest.tla"
      |> File.read!()
      |> String.replace("MODULE GlaTermTest", "MODULE MC")

    File.write!(Path.join(dir, "MC.tla"), root)
    File.cp!("test/tla/GlaTermTest.cfg", Path.join(dir, "MC.cfg"))
    {:finished, out} = TLC.run(dir)
    assert Output.parse(out).outcome == :no_error, out
  end

  test "buggy counter: the property is violated" do
    out = run("counter_buggy", @generic ++ ["NoLostIncrement"])
    assert out.outcome == {:invariant, "NoLostIncrement"}
    assert length(out.trace) > 5
  end

  @tag :full
  test "buggy counter: terminal counter values are exactly {1, 2}" do
    out = run("counter_buggy", @generic)
    assert out.outcome == :no_error
    assert Enum.sort(out.terminals) == [1, 2]
  end

  test "repaired counter: passes, terminal value is exactly {2}" do
    out = run("counter_fixed", @generic ++ ["NoLostIncrement"])
    assert out.outcome == :no_error
    assert out.terminals == [2]
  end

  @tag :full
  test "repaired counter: the successful terminal state is reachable" do
    out = run("counter_fixed", ["GlaNotSuccess"])
    assert out.outcome == {:invariant, "GlaNotSuccess"}
  end

  @tag :full
  test "mailbox bound exceeded stops the run as a halt, not as a deadlock or a pass" do
    dir =
      RunDir.prepare(
        "hand_overflow",
        ["scenarios/counter_props.tla", "test/hand_models/counter_buggy/GlaCode.tla"],
        %{
          "MC.tla" => RunDir.root("counter_props", true, %{@bounds | max_mailbox: 1}),
          "MC.cfg" => RunDir.cfg(@constants, @generic)
        }
      )

    {:finished, raw} = TLC.run(dir)
    out = Output.parse(raw)
    assert out.outcome == {:invariant, "GlaNoHalt"}
    assert ["overflow", "mailbox", {:mv, "srv"}] = List.last(out.trace).vars["halt"]
  end
end
