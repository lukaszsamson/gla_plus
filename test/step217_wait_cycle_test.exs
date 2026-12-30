Code.require_file("fixtures/step217_wait.ex", __DIR__)

defmodule GlaPlus.Step217WaitCycleTest do
  # A call can be answered by whoever has its tag (step 214). A cycle of calls
  # is a deadlock only if nobody outside it can (step 217): `NoWaitCycle` had
  # a counterexample in programs that go on. The runs on the BEAM are here too.
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, TwoNodes}
  alias Fix.Step217.Wait

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000
  @fixture "test/fixtures/step217_wait.ex"

  defp model(name, args, opts \\ []) do
    Check.run(
      Map.merge(
        %{
          name: "step217_wait_#{name}",
          files: [@fixture],
          clients: [alice: {Wait, :run, args}],
          checks: [:one_outcome],
          bounds: %{max_spawns: 3}
        },
        Map.new(opts)
      )
    )
  end

  # What the program does on the BEAM: `{:ok, result}`, or nil if it has none
  # in time. Its processes are not linked to each other: they are ended.
  defp beam(fun, args, wait \\ 10_000) do
    before = Process.list()
    task = Task.async(Wait, fun, args)
    result = Task.yield(task, wait) || Task.shutdown(task, :brutal_kill)

    for pid <- Process.list() -- before,
        {:dictionary, d} <- [Process.info(pid, :dictionary)],
        match?({Wait, _, _}, d[:"$initial_call"]),
        do: Process.exit(pid, :kill)

    result
  end

  defp passes(r) do
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    r
  end

  defp stuck(r) do
    assert {r.kind, r.property} == {:counterexample, "NoWaitCycle"}, Check.format(r)
    r
  end

  defp helper(fun),
    do: [clients: [alice: {Wait, :run, [:sent, {:pid, :bob}]}, bob: {Wait, fun, []}]]

  # A process that answers when the server has been told by the caller, in
  # `args` of `run/2`: the model and the BEAM have the one result.
  defp answered(name, args, opts \\ []) do
    passes(model(name, args, opts))
    assert beam(:run, args) == {:ok, :done}
  end

  defp deadlock(name, how, opts \\ []) do
    stuck(model(name, [how], opts))
    assert beam(:run, [how], 200) == nil
  end

  describe "somebody outside the cycle answers" do
    test "a process that the server started with the tag" do
      answered("spawned", [:spawned])
    end

    test "a server that keeps the tag in its state" do
      answered("state", [:state])
    end

    test "a process that keeps the tag in its dictionary" do
      answered("dictionary", [:dictionary])
    end

    test "a timer" do
      answered("timer", [:timer])
    end

    test "a process that the tag is on its way to" do
      passes(model("on_its_way", [], helper(:helps) ++ [async_signals: :all]))
      bob = spawn(&Wait.helps/0)
      assert beam(:run, [:sent, bob]) == {:ok, :done}
    end

    test "a process that reads the tag in a table" do
      opts = [
        shared_ets: true,
        clients: [
          alice: {Wait, :run, [:table, {:pid, :bob}]},
          bob: {Wait, :helps_from_table, []}
        ]
      ]

      passes(model("table", [], opts))
      bob = spawn(&Wait.helps_from_table/0)
      assert beam(:run, [:table, bob]) == {:ok, :done}
    end

    @tag :full
    test "a process that reads the tag in :persistent_term" do
      clients = [
        alice: {Wait, :run, [:term, {:pid, :bob}]},
        bob: {Wait, :helps_from_term, []}
      ]

      passes(model("term", [], clients: clients))
      on_exit(fn -> :persistent_term.erase(:step217) end)
      bob = spawn(&Wait.helps_from_term/0)
      assert beam(:run, [:term, bob]) == {:ok, :done}
    end

    test "a process of another node" do
      r = passes(model("nodes", [], [nodes: [left: [:alice], right: [:bob]]] ++ helper(:helps)))
      dir = Path.join(System.tmp_dir!(), "step217_wait_#{System.pid()}")
      on_exit(fn -> File.rm_rf!(dir) end)
      TwoNodes.compile(dir, [@fixture])
      outcomes = for t <- r.terminals, do: {t.alice, t.bob}
      RealRuns.among([RealRuns.two(dir, Wait, :left, :right)], outcomes)
    end
  end

  describe "somebody outside has the tag: whether it can answer is asked afterwards" do
    test "it does, whatever others do meanwhile" do
      clients = [alice: {Wait, :run, [:state]}, bob: {Wait, :counts, [5]}]
      r = passes(model("beside", [], clients: clients))
      # one search more, however many states there are with the cycle
      assert Enum.map(r.stats.tlc_runs, &elem(&1, 0)) == ["MC", "wait"]
    end

    test "after a wait in a timer" do
      answered("slow_timer", [:slow_timer])
    end

    test "... which the bounds do not let fire: not known" do
      r = model("timer_bound", [:slow_timer], bounds: %{max_spawns: 3, max_timer_fires: 0})
      assert r.kind == :inconclusive and r.reason =~ "timers never fire", Check.format(r)
    end

    @tag :full
    test "after another cycle was answered" do
      clients = [
        alice: {Wait, :first, [{:pid, :carol}]},
        bob: {Wait, :run, [:sent, {:pid, :carol}]},
        carol: {Wait, :helps_after, []}
      ]

      passes(model("chained", [], clients: clients, bounds: %{max_spawns: 6}))
      carol = spawn(&Wait.helps_after/0)
      other = Task.async(fn -> Wait.run(:sent, carol) end)
      assert beam(:first, [carol]) == {:ok, :done}
      assert Task.await(other) == :done
    end

    test "it waits for what nobody sends, and the program never rests" do
      clients = [
        alice: {Wait, :run, [:idle]},
        bob: {Wait, :ping, [{:pid, :carol}]},
        carol: {Wait, :ping, [{:pid, :bob}]}
      ]

      r = stuck(model("idle", [], clients: clients, checks: []))
      assert Enum.map(r.stats.tlc_runs, &elem(&1, 0)) == ["MC", "wait", "waits"]
      assert beam(:run, [:idle], 200) == nil
    end
  end

  describe "nobody can answer: a deadlock, found where the last of the cycle calls" do
    test "nobody has the tag" do
      r = stuck(model("nobody", [:nobody]))
      # alice starts two servers and calls, and A and B take their calls
      assert length(r.trace) == 7
      assert beam(:run, [:nobody], 200) == nil
    end

    test "... however large the rest of the program is" do
      many = for c <- [:bob, :carol, :dave], do: {c, {Wait, :counts, [100]}}

      stuck(
        model("large", [],
          clients: [alice: {Wait, :run, [:nobody]}] ++ many,
          bounds: %{max_spawns: 2, max_int: 200},
          timeout: 60
        )
      )
    end

    test "who had the tag has ended" do
      deadlock("dead", :dead)
    end

    test "who has the tag waits for one of the cycle" do
      deadlock("blocked", :blocked)
    end

    test "the caller itself has the tag, in its mailbox" do
      deadlock("itself", :itself)
    end

    test "the tag is on its way to the caller itself" do
      stuck(model("to_itself", [:itself], async_signals: :all))
    end

    test "a third server of the cycle has the tag" do
      stuck(model("circle", [], clients: [alice: {Wait, :circle, []}]))
      assert beam(:circle, [], 200) == nil
    end
  end
end
