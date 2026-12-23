defmodule GlaPlus.ExamplesDistributedTest do
  @moduledoc """
  The two-node example of the guide "Distributed scenarios"
  (`examples/single_holder`), as the guide runs it.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000

  defp check(file), do: Check.run(Scenario.load("examples/single_holder/" <> file))

  # (the nodes of the generated script are real ones: step 130)
  defp replayed(r, file) do
    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, Scenario.load("examples/single_holder/" <> file)))
    {out, status} = System.cmd("elixir", [path], stderr_to_stdout: true)
    assert status == 0 and out =~ ~r/^REPRODUCED$/m, out
  end

  @tag :full
  test "while the nodes are apart both instances are the holder" do
    r = check("split_brain.exs")

    assert r.kind == :counterexample and r.property =~ "Example.HolderLaws.at_most_one/1",
           Check.format(r)

    assert Enum.any?(r.trace, &(&1.proc == "operator" and &1.text =~ "disconnect(:left)"))
    replayed(r, "split_brain.exs")
  end

  test "instances that decide again when a node comes back: one holder at the end" do
    r = check("after_heal.exs")
    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end

  test "instances that keep what they have: two holders at the end" do
    r = check("keep_after_heal.exs")

    assert r.kind == :counterexample and r.property =~ "Example.HolderLaws.exactly_one/1",
           Check.format(r)

    replayed(r, "keep_after_heal.exs")
  end
end
