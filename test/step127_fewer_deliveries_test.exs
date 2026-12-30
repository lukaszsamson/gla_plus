defmodule GlaPlus.Step127FewerDeliveriesTest do
  @moduledoc """
  `node_steps: :together`, what step 127 added (`GlaFarEnd` and
  `GlaKindTaken` in GlaKernel.tla): where no other process of its node
  can run, a process takes its next message, begins a receive, sends to
  another node and asks for the connected nodes before all other steps.
  The message is on its way from then on, and arrives at any moment as
  before.

  Cutting a link can change the result of a send or a lookup that went
  first. When `GlaFarOk` detects such an order the check runs again without
  these steps (`stats.node_steps_far`), keeping the rest of the option.
  A due timer or a pending `:pg` update can still trigger this retry even
  though both can proceed with messages in flight since step 216.

  Each scenario compares verdicts and ends with the steps apart and
  together. The copies of the kernel with a condition removed show which
  orders are lost. Both timer examples now keep both orders even without
  the guard. To run the generated programs (`GlaPlus.Fuzz.Race`):

      GLA_FUZZ_RACE=40 GLA_FUZZ_SEED=7 mix test test/step127_fewer_deliveries_test.exs

  straight-line ones (`GLA_FUZZ_RACE`, default 6) and ones with recursion
  (`GLA_FUZZ_GROWN`, default 12: loops that send to a gone pid or to a
  name nobody has, sleep or poll for no time, beside monitors, links and
  cuts). Each is checked with the steps apart (forced) and together, and
  the two must agree. The share taken with the steps together and to a
  verdict on both sides is counted. With either fix of step 131 taken out
  of a copy of the kernel, some grown program of each of three seeds
  differs (tag `:race_acceptance`).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check
  alias GlaPlus.Fuzz.Race

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @fixture "test/fixtures/fewer_deliveries.ex"

  defp three(name, [fa, fb, fc], opts) do
    Map.merge(
      %{
        name: "fewer_deliveries_" <> name,
        files: [@fixture],
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        clients: [
          alice: {Fix.FewerDeliveries, fa, [{:pid, :bob}, {:pid, :carol}]},
          bob: {Fix.FewerDeliveries, fb, [{:pid, :alice}, {:pid, :carol}]},
          carol: {Fix.FewerDeliveries, fc, [{:pid, :alice}, {:pid, :bob}]}
        ],
        keep_alive: [:alice, :bob, :carol],
        clock: :quiet,
        bounds: %{max_int: 10_000, max_mailbox: 6},
        checks: [:one_outcome],
        skip_generic: ["NoCrash"]
      },
      Map.new(opts)
    )
  end

  # the scenario with the steps apart and together: the same verdict and
  # the same ends of runs
  defp both(name, funs, opts \\ []) do
    apart =
      Check.run(
        %{
          GlaPlus.Scenario.new(three(name <> "_apart", funs, opts))
          | node_steps: :forced_apart
        },
        one_outcome_trace: false
      )

    together =
      Check.run(three(name <> "_together", funs, [node_steps: :together] ++ opts),
        one_outcome_trace: false
      )

    assert apart.terminals != nil, Check.format(apart)
    assert {together.kind, together.property} == {apart.kind, apart.property}
    assert Enum.sort(together.terminals) == Enum.sort(apart.terminals)
    assert together.stats[:node_steps_first] == nil
    {apart, together}
  end

  # the scenario with the steps together on a copy of the kernel with
  # `from` (once in it) replaced by `to`
  defp wrong(name, funs, {from, to}, opts \\ []) do
    Race.with_kernel({to, from}, fn ->
      Check.run(three(name <> "_wrong", funs, [node_steps: :together] ++ opts),
        one_outcome_trace: false
      )
    end)
  end

  defp ends(r, who),
    do: r.terminals |> Enum.map(&Map.fetch!(&1, who)) |> Enum.uniq() |> Enum.sort()

  defp oks(values), do: Enum.sort(for v <- values, do: {:ok, v})

  # what was said first had been too early
  defp again?(r), do: match?(%{why: "GlaFarOk"}, r.stats[:node_steps_far])

  describe "another node's step does not commute: found, and checked again" do
    @tag :full
    test "a message, and the receiver cuts the link" do
      {_, r} = both("cut", [:sends, :idle, :cuts_takes])

      # {1, 2}: sent behind the cut, over a link made again; {1, 1}:
      # arrived before the cut
      assert ends(r, :carol) == oks([{1, 1}, {1, 2}, {:none, 1}])
      assert again?(r)
    end

    @tag :full
    test "the connected nodes, and a cut" do
      {_, r} = both("look", [:looks, :idle, :cuts])
      assert ends(r, :alice) == oks([1, 2])
      assert again?(r)
    end

    @tag :full
    test "monitor_nodes, and a cut" do
      {_, r} = both("subscribe", [:subscribes, :idle, :cuts])
      assert ends(r, :alice) == oks([:down, :none])
      assert again?(r)
    end

    @tag :full
    test "a message for a process that ends, whose watcher then cuts the link" do
      {_, r} =
        both("dead_cut", [:sends_looks, :watches_cuts, :ends],
          nodes: [a: [:alice], b: [:bob, :carol]]
        )

      # 1: sent behind the cut, and the link was made again for it
      assert ends(r, :alice) == oks([0, 1])
      assert again?(r)
    end

    @tag :full
    test "a timer of no time" do
      {_, r} = both("timer", [:sends, :idle, :ticks])
      assert ends(r, :carol) == oks([{1, :tick}, {:tick, 1}])
      assert again?(r)
    end

    test "a :pg scope that hears of the end of a member" do
      {_, r} =
        both("pg", [:sends, :idle, :forgets],
          bounds: %{max_int: 10_000, max_mailbox: 6, max_spawns: 2}
        )

      assert {:ok, {0, :none}} in ends(r, :carol)
      assert again?(r)
    end
  end

  @tag :full
  test "a node that stops: the steps of a node are apart" do
    apart = Check.run(three("stop_apart", [:sends, :stops, :takes], []), one_outcome_trace: false)

    r =
      Check.run(three("stop_together", [:sends, :stops, :takes], node_steps: :together),
        one_outcome_trace: false
      )

    assert File.read!("_gla/runs/fewer_deliveries_stop_together/GlaCode.tla") =~
             "GlaCuts == FALSE"

    assert {r.kind, r.property, Enum.sort(r.terminals)} ==
             {apart.kind, apart.property, Enum.sort(apart.terminals)}

    assert ends(r, :carol) == oks([1, :none])
    assert r.stats.node_steps_first
  end

  describe "the steps go first" do
    @tag :full
    test "a timer that is due when the message is sent: not this send" do
      {_, r} = both("due", [:sends_later, :idle, :ticks_later])
      assert ends(r, :carol) == oks([{1, :tick}, {:tick, 1}])
      refute again?(r)
    end

    @tag :full
    test "the sender cuts the link behind its message" do
      {apart, r} = both("own_cut", [:sends_cuts, :idle, :takes])
      assert ends(r, :carol) == oks([1, :none])
      refute again?(r)
      assert r.stats.distinct < apart.stats.distinct
    end

    @tag :full
    test "two senders and a receiver that picks" do
      {apart, r} = both("picks", [:sends_two, :sends_four, :picks])

      # 1 before 2 but where 2 was picked, and 4 anywhere
      for {:ok, {_, b, c, d} = all} <- ends(r, :carol) do
        rest = Enum.reject([b, c, d], &(&1 == :none))
        assert Enum.sort(rest ++ List.delete([elem(all, 0)], :none)) == [1, 2, 4]

        assert elem(all, 0) == 2 or
                 Enum.find_index(rest, &(&1 == 1)) < Enum.find_index(rest, &(&1 == 2))
      end

      assert length(ends(r, :carol)) == 5
      refute again?(r)
      assert r.stats.distinct < apart.stats.distinct
    end

    @tag :full
    test "a name that goes from one process to another while messages to it are sent" do
      {apart, r} =
        both("names", [:sends_names, :had_name, :gets_name],
          nodes: [a: [:alice], b: [:bob, :carol]]
        )

      assert length(r.terminals) > 4
      refute again?(r)
      assert r.stats.distinct < apart.stats.distinct
    end

    @tag :full
    test "the sender ends behind its message" do
      {_, r} = both("dies", [:sends_dies, :idle, :watches_takes])
      assert ends(r, :carol) == oks([{:boom, 1}, {:noproc, 1}])
      refute again?(r)
    end

    @tag :full
    test "the sender is killed by a process of its node" do
      {_, r} =
        both("killed", [:sends, :kills, :takes], nodes: [a: [:alice, :bob], b: [:carol]])

      assert ends(r, :carol) == oks([1, :none])
      assert {:exit, :killed} in ends(r, :alice)
      refute again?(r)
    end

    @tag :full
    test "a server that takes messages of two nodes" do
      {apart, r} =
        both("server", [:idle, :idle, :idle],
          servers: [srv: {Fix.FewerDeliveries.Passes, {:pid, :carol}}],
          nodes: [a: [:alice], b: [:bob, :srv], c: [:carol]],
          clients: [
            alice: {Fix.FewerDeliveries, :tells, [{:pid, :srv}, :x]},
            bob: {Fix.FewerDeliveries, :idle, [:x, :x]},
            carol: {Fix.FewerDeliveries, :picks, [:x, :x]}
          ]
        )

      refute again?(r)
      assert r.stats.distinct < apart.stats.distinct
    end
  end

  describe "a wrong copy of the kernel loses an end" do
    # Once the missing name has been looked up, the DOWN travels behind
    # what the carrier already sent. Prioritising the send puts it ahead
    # in every run unless GlaFarOk catches this particular DOWN.
    @tag :full
    test "a send cannot overtake the noproc of a remote name monitor" do
      funs = [:sends, :idle, :watches_name]
      {_, good} = both("carrier", funs)
      assert {good.kind, good.property} == {:counterexample, "one_outcome"}
      assert again?(good)
      assert ends(good, :carol) == oks([:message, :noproc])

      bad =
        wrong("carrier", funs, {~S|\E d \in sys'.doomed : Len(d) = 6 /\ ~IsPid(d[6])|, "FALSE"})

      assert bad.kind == :pass and bad.exhaustive, Check.format(bad)
      assert ends(bad, :carol) == oks([:message])
    end

    # No cut occurs here. GlaFarLook must leave the read until after
    # the connection is made in some runs, with no retry to save it.
    @tag :full
    test "a look cannot go ahead of a send that connects the two nodes" do
      funs = [:sends, :idle, :looks]
      opts = [links: []]
      {_, good} = both("dial", funs, opts)
      assert {good.kind, good.property} == {:counterexample, "one_outcome"}
      refute again?(good)
      assert ends(good, :carol) == oks([0, 1])

      bad =
        wrong(
          "dial",
          funs,
          {~S|/\ \A gla_n \in GlaNodes : Linked(sys, NodeAt(p), gla_n)|, "/\\ TRUE"},
          opts
        )

      assert bad.kind == :pass and bad.exhaustive, Check.format(bad)
      assert ends(bad, :carol) == oks([0])
    end

    @never_again {"GlaFarOk == ~gla_far.bad", "GlaFarOk == TRUE"}

    test "with GlaFarOk always true: the message sent behind the cut" do
      r = wrong("cut", [:sends, :idle, :cuts_takes], @never_again)
      assert ends(r, :carol) == oks([{1, 1}, {:none, 1}])
    end

    test "... one of the two numbers of nodes: the verdict is another" do
      r = wrong("look", [:looks, :idle, :cuts], @never_again)
      assert r.kind == :pass
      assert ends(r, :alice) == oks([2])
    end

    # (these two lost {:tick, 1} until step 216, when a timer waited until nothing
    # was on its way: what the kernel does for them loses nothing if left out)
    @tag :full
    test "... but not the timer that fires before the message is there" do
      r = wrong("timer", [:sends, :idle, :ticks], @never_again)
      assert {r.kind, r.property} == {:counterexample, "one_outcome"}
      assert ends(r, :carol) == oks([{1, :tick}, {:tick, 1}])
    end

    test "... nor does a send that goes first although a timer is due" do
      r =
        wrong(
          "due",
          [:sends_later, :idle, :ticks_later],
          {~S|o.tag \in {"send", "cast"} /\ ~GlaSettles({})|, ~S|o.tag \in {"send", "cast"}|}
        )

      assert ends(r, :carol) == oks([{1, :tick}, {:tick, 1}])
    end

    @tag :full
    test "a node that stops is seen by GlaFarOk too, where the code has no cut" do
      # (GlaNodeStepsOk has it first: taken out here)
      r =
        wrong(
          "stop",
          [:sends, :stops, :takes],
          {~S|/\ sys.down = {} /\ \A q \in Procs : ~(NodeWait(q) /\ frame[q].wait.gn = "node_stop")|,
           ""}
        )

      assert again?(r)
      assert ends(r, :carol) == oks([1, :none])
    end

    test "a message that leaves with a burial is not noted" do
      r =
        wrong(
          "dead_cut",
          [:sends_looks, :watches_cuts, :ends],
          {~s(IF last'.act = "signal" THEN {}), "IF TRUE THEN {}"},
          nodes: [a: [:alice], b: [:bob, :carol]]
        )

      assert ends(r, :alice) == oks([0])
    end

    @tag :full
    test "a step goes first beside a process that can run: the end of the sender before it sends" do
      r =
        wrong(
          "killed",
          [:sends, :kills, :takes],
          {"ELSE IF GlaAlone(p) THEN GlaKindAlone", "ELSE IF GlaNodeSteps THEN GlaKindAlone"},
          nodes: [a: [:alice, :bob], b: [:carol]]
        )

      refute {{:exit, :killed}, {:ok, :none}} in for(e <- r.terminals, do: {e.alice, e.carol})
    end
  end

  @tag :race
  @tag :full
  test "generated programs: the same verdict and the same ends of runs" do
    n = String.to_integer(System.get_env("GLA_FUZZ_RACE") || "6")
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "1")
    dir = Race.tmp_dir("gla_fuzz_race")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    results =
      for k <- 1..n do
        flavour = Enum.at([:all, :cuts, :names, :timers, :deaths, :plain], rem(k, 6))
        :rand.seed(:exsss, {seed, k, 127})
        program = Race.program(flavour, 2)
        mod = Module.concat(Fix, "GenRace#{seed}x#{k}")
        file = Path.join(dir, "gen_race_#{k}.ex")
        File.write!(file, Race.source(mod, program))

        {apart, together, reduced} =
          Race.both_reduced("fuzz_race_#{seed}_#{k}", mod, file, program)

        context = "seed #{seed}, program #{k}: #{inspect(program, limit: :infinity)}"
        verdict = Race.compare(apart, together)
        assert verdict == :same, context
        %{apart: apart, together: together, reduced: reduced}
      end

    compared = Enum.count(results, &(&1.apart.terminals != nil))
    c = Race.tally(results)
    IO.puts("\nstraight-line programs, seed #{seed}: " <> counts(c))

    assert compared * 2 > n, "not compared: #{n - compared} of #{n}"
    # (a comparison in which the steps together fell back to apart proves nothing)
    assert c.reduced * 2 >= n, counts(c)
  end

  defp counts(c),
    do:
      "of #{c.n} programs #{c.reduced} with the steps together, #{c.conclusive} with a verdict " <>
        "on both sides, #{c.both} with both (#{c.stopped} with the steps together to no verdict)"

  # Programs with recursion (`GlaPlus.Fuzz.Race.grow/1`). Each entry is a
  # `{seed, program}` whose difference is known and kept to be looked at;
  # any other difference fails the test. None is known.
  @known_differences []

  # `fun` with a directory for the grown programs
  defp in_dir(fun) do
    dir = Race.tmp_dir("gla_grown")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    fun.(dir)
  end

  defp differs?(r), do: match?({:differ, _}, r.verdict)

  defp describe_difference(r),
    do:
      "seed #{r.seed}, program #{r.k}: #{inspect(r.verdict, limit: :infinity)}\n" <>
        "#{inspect(r.program, limit: :infinity)}\n#{r.source}"

  @grown_default 12

  @tag :race
  @tag :full
  test "generated programs with recursion: apart and together agree" do
    n = String.to_integer(System.get_env("GLA_FUZZ_GROWN") || "#{@grown_default}")
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "1")
    results = in_dir(&Race.grown(seed, n, 2, &1))
    differ = Enum.filter(results, &differs?/1)
    c = Race.tally(results)

    IO.puts("\ngrown programs, seed #{seed}: #{counts(c)}, #{length(differ)} differ")

    unknown = for r <- differ, {r.seed, r.k} not in @known_differences, do: r
    assert unknown == [], Enum.map_join(unknown, "\n\n", &describe_difference/1)
    # (a comparison in which the steps together fell back to apart proves
    # nothing, and neither do two checks that stopped without a verdict)
    assert c.both * 2 >= n, counts(c)
  end

  # The generator has to be able to catch what it is for: with either
  # fix of step 131 taken out of a copy of the kernel, some program of
  # the default size differs (a pass together where apart finds the
  # crash), and on each of three seeds: `Race.shape/1` makes a quarter of
  # the programs for each of the two. The programs of a seed are compared
  # until one differs. Not in `--only race`: fixed seeds, not the one of
  # the day.
  @acceptance_seeds [1, 2, 3]

  for {bug, _} <- Race.old_kernels() do
    @tag :race_acceptance
    @tag :full
    test "generated programs with recursion catch the old kernel: #{bug}" do
      found =
        in_dir(fn dir ->
          Race.with_kernel(Race.old_kernels()[unquote(bug)], fn ->
            for seed <- @acceptance_seeds do
              {seed,
               Enum.find(1..@grown_default, fn k ->
                 differs?(Race.grown_one(seed, k, 2, dir, "#{unquote(bug)}"))
               end)}
            end
          end)
        end)

      IO.puts(
        "\nthe kernel without the fix #{unquote(bug)}: " <>
          Enum.map_join(found, ", ", fn {seed, k} -> "seed #{seed}: program #{k || "none"}" end)
      )

      for {seed, k} <- found,
          do: assert(k, "no grown program of seed #{seed} finds the old kernel #{unquote(bug)}")
    end
  end
end
