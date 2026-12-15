defmodule GlaPlus.RealOutcomeTest do
  # What the helper of the real-node tests makes of a run that came late
  # (no nodes here: the runs are canned).
  use ExUnit.Case, async: true

  alias GlaPlus.RealOutcome

  @moduletag :tmp_dir

  # each run takes the next {notes, result}
  defp runs(dir, canned) do
    {:ok, agent} = Agent.start_link(fn -> canned end)

    run = fn ->
      {notes, result} = Agent.get_and_update(agent, fn [next | rest] -> {next, rest} end)
      File.write!(Path.join(dir, "timeline"), notes)
      result
    end

    {run, fn -> length(Agent.get(agent, & &1)) end}
  end

  @on_time "start a 10\nstart b 15\n"
  @late "start a 10\nstart b 15\nlate n 100 161\n"

  test "a late run that differs is done again", %{tmp_dir: dir} do
    {run, left} = runs(dir, [{@late, :other}, {@on_time, :same}, {@on_time, :same}])
    assert RealOutcome.check(dir, run, &(&1 == :same), :same) == :ok
    assert left.() == 1
  end

  test "a run on time that differs fails at once", %{tmp_dir: dir} do
    {run, left} = runs(dir, [{@on_time, :other}, {@on_time, :same}])

    e =
      assert_raise ExUnit.AssertionError, fn ->
        RealOutcome.check(dir, run, &(&1 == :same), :same)
      end

    assert e.message =~ "every moment came when it was due"
    assert e.message =~ ~s([{"a", 0}, {"b", 5}])
    assert left.() == 1
  end

  test "three late runs that differ fail and say so", %{tmp_dir: dir} do
    {run, left} = runs(dir, List.duplicate({@late, :other}, 4))

    e =
      assert_raise ExUnit.AssertionError, fn ->
        RealOutcome.check(dir, run, &(&1 == :same), :same)
      end

    assert e.message =~ "n 100 161"
    assert e.message =~ "run 3 of 3"
    assert left.() == 1
  end
end
