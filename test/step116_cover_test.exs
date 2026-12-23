defmodule GlaPlus.Step116CoverTest do
  @moduledoc """
  Step 116: `cover:` and `cover_finally:`, what the runs of a scenario
  must reach.

  An entry is a predicate of the view, as for `invariants:` and
  `finally:`. `cover:` asks for some reachable state in which it is
  true, `cover_finally:` for some end of a run. Every result lists each
  entry as reached or not; a check that would have passed with an entry
  that no run reached is `:not_covered`, which is not a pass.

  The fixture (test/fixtures/cover.ex) is a counter that is busy between
  a bump and the rest that follows it: `busy` is true in a state between
  and false at every end, `bumped` true from the bump on, `over(n)`
  never.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, Scenario}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000

  @fix Fix.Cover

  defp counter(name, more) do
    Map.merge(
      %{
        name: "cover_#{name}",
        files: ["test/fixtures/cover.ex"],
        servers: [counter: {Fix.Cover.Counter, 0}],
        clients: [alice: {@fix, :bump, [{:pid, :counter}]}],
        finally: [{@fix, :counted, [1]}]
      },
      Map.new(more)
    )
  end

  defp status(r), do: Map.new(r.cover, &{&1.name, &1.status})

  describe "an exhaustive check" do
    @tag :full
    test "an entry that is reached: a pass, and the entry says reached" do
      r = Check.run(counter("reached", cover: [{@fix, :bumped}, busy: {@fix, :busy}]))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert status(r) == %{"Fix.Cover.bumped" => :reached, busy: :reached}
      assert Check.format(r) =~ "cover: Fix.Cover.bumped reached; busy reached"

      # a run to a state in which it is true, on demand
      assert {:ok, trace} = Check.cover_witness(r, :busy)
      assert trace != []
      assert List.last(trace).text =~ "handle_call(:bump)"
      assert {:error, _} = Check.cover_witness(r, :nothing)
    end

    @tag :full
    test "an entry no run reaches turns what would be a pass into :not_covered" do
      r = Check.run(counter("not_reached", cover: [{@fix, :bumped}, {@fix, :over, [3]}]))

      assert r.kind == :not_covered and r.exhaustive, Check.format(r)
      assert status(r) == %{"Fix.Cover.bumped" => :reached, "Fix.Cover.over(3)" => :not_reached}
      assert r.reason =~ "Fix.Cover.over(3)"
      assert Check.format(r) =~ "NOT COVERED"
      assert Check.format(r) =~ "Fix.Cover.over(3) NOT REACHED in any run"
      assert {:error, msg} = Check.cover_witness(r, "Fix.Cover.over(3)")
      assert msg =~ "not reached"

      # (the same scenario without the entry passes)
      assert Check.run(counter("not_reached_without", cover: [{@fix, :bumped}])).kind == :pass

      # GlaPlus.Laws.check!/2 does not take it
      assert_raise Laws.Error, fn ->
        Laws.check!([counter("not_reached_law", cover: [{@fix, :never}])])
      end
    end

    @tag :full
    test "true in a state between, never at an end: cover: reached, cover_finally: not" do
      r = Check.run(counter("between", cover: [{@fix, :busy}]))
      assert r.kind == :pass, Check.format(r)

      r = Check.run(counter("between_end", cover_finally: [{@fix, :busy}, {@fix, :bumped}]))
      assert r.kind == :not_covered, Check.format(r)

      assert r.cover == [
               %{name: "Fix.Cover.busy", at: :end, status: :not_reached, config: "cover_2.cfg"},
               %{name: "Fix.Cover.bumped", at: :end, status: :reached, config: "cover_3.cfg"}
             ]

      assert r.reason =~ "Fix.Cover.busy (cover_finally:, at an end of a run)"
    end

    @tag :full
    test "cut by a bound: not reached within the bounds, still :not_covered" do
      r =
        Check.run(
          counter("within_bounds",
            clients: [alice: {@fix, :bump, [{:pid, :counter}]}, waiter: {@fix, :later, []}],
            keep_alive: [:waiter],
            bounds: %{max_timer_fires: 0},
            cover: [{@fix, :bumped}, {@fix, :over, [3]}]
          )
        )

      assert r.kind == :not_covered and not r.exhaustive, Check.format(r)

      assert status(r) == %{
               "Fix.Cover.bumped" => :reached,
               "Fix.Cover.over(3)" => :not_reached_within_bounds
             }

      assert r.reason =~ "within the bounds"
      assert Check.format(r) =~ "(not exhaustive)"
    end

    test "with a counterexample: the entries as far as the search went; the verdict stays" do
      r =
        Check.run(
          counter("counterexample",
            finally: [{@fix, :counted, [2]}],
            cover: [{@fix, :bumped}, {@fix, :over, [3]}]
          )
        )

      assert {r.kind, r.property} == {:counterexample, "Fix.Cover.counted/2"}, Check.format(r)
      # (bumped is true before any run ends; the search stopped at the
      # first end, so what it had not reached is not known)
      assert status(r) == %{"Fix.Cover.bumped" => :reached, "Fix.Cover.over(3)" => :not_known}
      assert Check.format(r) =~ "Fix.Cover.over(3) not known"
    end

    @tag :full
    test "with :one_outcome: two outcomes are a counterexample, not :not_covered" do
      r =
        Check.run(%{
          name: "cover_one_outcome",
          files: ["examples/counter/counter.ex", "test/fixtures/cover.ex"],
          servers: [counter: {Example.Counter, 0}],
          clients: [
            alice: {Example.Client, :increment, [{:pid, :counter}]},
            bob: {Example.Client, :increment, [{:pid, :counter}]}
          ],
          bounds: %{max_int: 2},
          checks: [:one_outcome],
          cover: [{@fix, :never}]
        })

      assert {r.kind, r.property} == {:counterexample, "one_outcome"}, Check.format(r)
      # (the run that checked the properties went through every state)
      assert status(r) == %{"Fix.Cover.never" => :not_reached}
      assert r.trace != []
    end
  end

  describe "what is refused, and what stops the check" do
    test "a predicate that raises, also after it was reached, stops the check as unsupported" do
      r = Check.run(counter("raises", cover: [{@fix, :raises_late}]))
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "the property function Fix.Cover.raises_late/1 raised"
      assert r.reason =~ "rested"
    end

    test "a predicate that returns no boolean stops the check as unsupported" do
      r = Check.run(counter("not_boolean", cover: [{@fix, :not_boolean}]))
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "Fix.Cover.not_boolean/1 returned :yes, which is not true or false"
      assert status(r) == %{"Fix.Cover.not_boolean" => :not_known}
    end

    test "a misspelt function, or a wrong number of arguments, is an error" do
      e =
        assert_raise ArgumentError, fn ->
          Check.run(counter("misspelt", cover: [{@fix, :bumpd}]))
        end

      assert e.message =~ "Fix.Cover.bumpd/1 is not a function of Fix.Cover"

      e =
        assert_raise ArgumentError, fn ->
          Check.run(counter("arity", cover_finally: [over: {@fix, :over}]))
        end

      assert e.message =~ "Fix.Cover.over/1 is not a function"
      assert e.message =~ "has the arities [2]"
    end

    test "entries that are no functions, and two entries of one name, are refused" do
      for bad <- [[:bumped], [{@fix, :bumped, :x}], [{1, {@fix, :bumped}}]] do
        assert_raise ArgumentError, ~r/cover: takes/, fn ->
          Scenario.new(counter("bad", cover: bad))
        end
      end

      assert_raise ArgumentError, ~r/name their entries twice/, fn ->
        Scenario.new(counter("twice", cover: [{@fix, :bumped}], cover_finally: [{@fix, :bumped}]))
      end

      assert_raise ArgumentError, ~r/arguments of a law/, fn ->
        Scenario.new(counter("pid", cover: [{@fix, :over, [self()]}]))
      end
    end

    test "the ready-made entries of GlaPlus.Laws are told nodes of the scenario" do
      assert Laws.covers_partition(:a, :b) ==
               {GlaPlus.Laws.Distributed, :covers_partition, [:a, :b]}

      assert_raise ArgumentError, fn -> Laws.covers_partition(:a, :a) end

      s =
        counter("law_names",
          nodes: [left: [:counter], right: [:alice]],
          cover: [Laws.covers_partition(:left, :rigth)]
        )

      assert_raise ArgumentError, ~r/:rigth is not a node of the scenario/, fn ->
        Scenario.new(s)
      end

      assert_raise ArgumentError, ~r/covers_node_down: :nowhere is no node/, fn ->
        Scenario.new(counter("law_names2", cover: [Laws.covers_node_down(:nowhere)]))
      end
    end
  end

  describe "a random search" do
    @tag :full
    test "an entry it reached is reached; one it did not says nothing" do
      r =
        Check.run(
          counter("random",
            cover: [{@fix, :bumped}, {@fix, :over, [3]}],
            search: {:random, runs: 20, depth: 40, seed: 7}
          )
        )

      assert r.kind == :no_violation_found, Check.format(r)
      assert status(r) == %{"Fix.Cover.bumped" => :reached, "Fix.Cover.over(3)" => :not_known}
      assert Enum.any?(r.limits, &(&1 =~ "Fix.Cover.over(3) not reached in these random runs"))
      assert Check.format(r) =~ "not reached in these random runs (says nothing)"

      # the witness of a random search: its runs again, with the same seed
      assert {:ok, [_ | _]} = Check.cover_witness(r, "Fix.Cover.bumped")
    end
  end

  describe "node_steps: :together" do
    defp replicas(name, more) do
      Map.merge(
        %{
          name: "cover_#{name}",
          files: ["test/fixtures/dist_laws.ex", "test/fixtures/cover.ex"],
          node_steps: :together,
          nodes: [left: [:ra, :ca], right: [:rb, :cb]],
          servers: [
            ra: {Fix.DistLaws.Replica, {:union, {:pid, :rb}}},
            rb: {Fix.DistLaws.Replica, {:union, {:pid, :ra}}}
          ],
          clients: [
            ca: {Fix.DistLaws, :add, [{:pid, :ra}, 1]},
            cb: {Fix.DistLaws, :add, [{:pid, :rb}, 2]}
          ]
        },
        Map.new(more)
      )
    end

    test "cover: looks at every state, so the steps of a node are taken apart" do
      s = replicas("together_any", cover: [only_one: {@fix, :holds, [:ra, [1]]}])
      refute Scenario.node_steps?(Scenario.new(s))

      r = Check.run(s)
      assert r.kind == :pass, Check.format(r)
      assert status(r) == %{only_one: :reached}
      refute Enum.any?(r.assumptions, &(&1 =~ "node_steps: :together"))
    end

    @tag :full
    test "cover_finally: looks at the ends of runs, which are kept: the steps stay together" do
      s = replicas("together_end", cover_finally: [both: {@fix, :holds, [:ra, [1, 2]]}])
      assert Scenario.node_steps?(Scenario.new(s))

      r = Check.run(s)
      assert r.kind == :pass, Check.format(r)
      assert status(r) == %{both: :reached}
      assert Enum.any?(r.assumptions, &(&1 =~ "node_steps: :together"))
    end
  end
end
