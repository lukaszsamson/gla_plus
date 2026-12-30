defmodule GlaPlus.RealRunsTest do
  # What `GlaPlus.RealRuns` does again and what it does not.
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias GlaPlus.RealRuns

  # A process that has two timers and says in which order they came. With
  # `stall` it is busy for that long before it starts the second, so that
  # they come in the other order.
  defp timers(stall) do
    {pid, ref} =
      spawn_monitor(fn ->
        Process.send_after(self(), :late, 100)
        busy(System.monotonic_time(:millisecond) + stall)
        Process.send_after(self(), :early, 40)
        exit({:value, for(_ <- 1..2, do: receive(do: (m when m in [:late, :early] -> m)))})
      end)

    receive do: ({:DOWN, ^ref, :process, ^pid, {:value, value}} -> value)
  end

  defp busy(until),
    do: if(System.monotonic_time(:millisecond) < until, do: busy(until), else: :ok)

  # `fun` is given the number of the run, from 1 on
  defp counted(fun) do
    {:ok, runs} = Agent.start_link(fn -> 0 end)
    {fn -> fun.(Agent.get_and_update(runs, &{&1 + 1, &1 + 1})) end, runs}
  end

  test "timers in another order: again when a moment of the run was late, and it is printed" do
    {run, runs} = counted(fn n -> timers(if(n == 1, do: 300, else: 0)) end)

    printed =
      capture_io(:stderr, fn -> assert RealRuns.on_time([:early, :late], 20, run) end)

    assert printed =~ "a run is made again"
    assert printed =~ "[:late, :early]"
    assert Agent.get(runs, & &1) >= 2
  end

  test "three tries at most" do
    {run, runs} = counted(fn _ -> timers(300) end)

    capture_io(:stderr, fn ->
      assert_raise ExUnit.AssertionError, ~r/ms or more after they were due/, fn ->
        RealRuns.on_time([:early, :late], 20, run)
      end
    end)

    assert Agent.get(runs, & &1) == 3
  end

  test "another result, or another order without a late moment, fails at once" do
    for {run, expected} <- [
          {fn _ -> timers(300) end, [:early, :other]},
          {fn _ -> [2, 1] end, [1, 2]}
        ] do
      {run, runs} = counted(run)

      assert_raise ExUnit.AssertionError, fn -> RealRuns.on_time(expected, 20, run) end
      assert Agent.get(runs, & &1) == 1
    end
  end

  test "shows/4 tells a run with an argument the number of the try" do
    assert RealRuns.shows(&min(&1, 3), 3, [1, 2]) == [3, 2, 1]
  end

  test "no run is not one of the model's" do
    assert_raise FunctionClauseError, fn -> apply(RealRuns, :among, [[], [:a]]) end
  end

  # ---- the harness gives up on a node

  # (20 s: the harness waits for an answer four times)
  @tag :full
  @tag timeout: 300_000
  test "a program that blocks its node is made again once, and then fails" do
    dir = Path.join(System.tmp_dir!(), "gla_blocks_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    :ok = GlaPlus.TwoNodes.compile(dir, ["test/fixtures/blocks_node.ex"])

    printed =
      capture_io(:stderr, fn ->
        assert {:timeout, _} = catch_exit(RealRuns.two(dir, Fix.BlocksNode, :blocks, :done))
      end)

    assert [_, again] = String.split(printed, "a run on real nodes is made again")
    assert again =~ "while the functions ran"
  end
end
