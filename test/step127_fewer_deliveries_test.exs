defmodule GlaPlus.Step127FewerDeliveriesTest do
  @moduledoc """
  `node_steps: :together`, what step 127 added (`GlaFarEnd` and
  `GlaKindTaken` in GlaKernel.tla): where no other process of its node
  can run, a process takes its next message, begins a receive, sends to
  another node and asks for the connected nodes before all other steps.
  The message is on its way from then on, and arrives at any moment as
  before.

  A link that goes and what waits until nothing is on its way (a timer
  that is due, a `:pg` scope that hears of an end) do not commute with
  such a step. Where one of them comes in the same moment of the clock,
  the invariant `GlaFarOk` fails and the check is done again without
  these steps (`stats.node_steps_far`), the rest of the option as it was.

  Every scenario is checked with the steps apart and together: the same
  verdict, the same ends of runs, and the ends are written down. Then
  the copies of the kernel with one condition taken out, each of which
  loses an end; and generated programs (`GlaPlus.Fuzz.Race`):

      GLA_FUZZ_RACE=40 GLA_FUZZ_SEED=7 mix test test/step127_fewer_deliveries_test.exs

  straight-line ones (`GLA_FUZZ_RACE`, default 6) and ones with recursion
  (`GLA_FUZZ_GROWN`, default 12: loops that send to a gone pid or to a
  name nobody has, sleep or poll for no time, beside monitors, links and
  cuts). Each is checked with the steps apart (forced) and together, and
  the two must agree but in one known case (together inconclusive at
  the mailbox bound); the share taken with the steps together is
  counted. With either fix of step 131 taken out of a copy of the kernel,
  some grown program of seed 1 differs (tag `:race_acceptance`).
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
      Check.run(%{
        GlaPlus.Scenario.new(three(name <> "_apart", funs, opts))
        | node_steps: :forced_apart
      })

    together = Check.run(three(name <> "_together", funs, [node_steps: :together] ++ opts))
    assert apart.terminals != nil, Check.format(apart)
    assert {together.kind, together.property} == {apart.kind, apart.property}
    assert Enum.sort(together.terminals) == Enum.sort(apart.terminals)
    assert together.stats[:node_steps_first] == nil
    {apart, together}
  end

  # the scenario with the steps together on a copy of the kernel with
  # `from` (once in it) replaced by `to`
  defp wrong(name, funs, {from, to}, opts \\ []) do
    dir = Path.join(System.tmp_dir!(), "gla_127_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    # (one by one: the directory itself is a link in a build)
    for entry <- File.ls!(GlaPlus.RunDir.priv()),
        do: File.cp_r!(Path.join(GlaPlus.RunDir.priv(), entry), Path.join(dir, entry))

    file = Path.join(dir, "tla/GlaKernel.tla")
    text = File.read!(file)
    assert length(String.split(text, from)) == 2, "not once in the kernel: #{from}"
    File.write!(file, String.replace(text, from, to))
    before = System.get_env("GLA_PRIV")
    System.put_env("GLA_PRIV", dir)

    try do
      Check.run(three(name <> "_wrong", funs, [node_steps: :together] ++ opts))
    after
      if before, do: System.put_env("GLA_PRIV", before), else: System.delete_env("GLA_PRIV")
      File.rm_rf!(dir)
    end
  end

  defp ends(r, who),
    do: r.terminals |> Enum.map(&Map.fetch!(&1, who)) |> Enum.uniq() |> Enum.sort()

  defp oks(values), do: Enum.sort(for v <- values, do: {:ok, v})

  # what was said first had been too early
  defp again?(r), do: match?(%{why: "GlaFarOk"}, r.stats[:node_steps_far])

  describe "another node's step does not commute: found, and checked again" do
    test "a message, and the receiver cuts the link" do
      {_, r} = both("cut", [:sends, :idle, :cuts_takes])

      # {1, 2}: sent behind the cut, over a link made again; {1, 1}:
      # arrived before the cut
      assert ends(r, :carol) == oks([{1, 1}, {1, 2}, {:none, 1}])
      assert again?(r)
    end

    test "the connected nodes, and a cut" do
      {_, r} = both("look", [:looks, :idle, :cuts])
      assert ends(r, :alice) == oks([1, 2])
      assert again?(r)
    end

    test "monitor_nodes, and a cut" do
      {_, r} = both("subscribe", [:subscribes, :idle, :cuts])
      assert ends(r, :alice) == oks([:down, :none])
      assert again?(r)
    end

    test "a message for a process that ends, whose watcher then cuts the link" do
      {_, r} =
        both("dead_cut", [:sends_looks, :watches_cuts, :ends],
          nodes: [a: [:alice], b: [:bob, :carol]]
        )

      # 1: sent behind the cut, and the link was made again for it
      assert ends(r, :alice) == oks([0, 1])
      assert again?(r)
    end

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

  test "a node that stops: the steps of a node are apart" do
    apart = Check.run(three("stop_apart", [:sends, :stops, :takes], []))
    r = Check.run(three("stop_together", [:sends, :stops, :takes], node_steps: :together))

    assert File.read!("_gla/runs/fewer_deliveries_stop_together/GlaCode.tla") =~
             "GlaCuts == FALSE"

    assert {r.kind, r.property, Enum.sort(r.terminals)} ==
             {apart.kind, apart.property, Enum.sort(apart.terminals)}

    assert ends(r, :carol) == oks([1, :none])
    assert r.stats.node_steps_first
  end

  describe "the steps go first" do
    test "a timer that is due when the message is sent: not this send" do
      {_, r} = both("due", [:sends_later, :idle, :ticks_later])
      assert ends(r, :carol) == oks([{1, :tick}, {:tick, 1}])
      refute again?(r)
    end

    test "the sender cuts the link behind its message" do
      {apart, r} = both("own_cut", [:sends_cuts, :idle, :takes])
      assert ends(r, :carol) == oks([1, :none])
      refute again?(r)
      assert r.stats.distinct < apart.stats.distinct
    end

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

    test "a name that goes from one process to another while messages to it are sent" do
      {apart, r} =
        both("names", [:sends_names, :had_name, :gets_name],
          nodes: [a: [:alice], b: [:bob, :carol]]
        )

      assert length(r.terminals) > 4
      refute again?(r)
      assert r.stats.distinct < apart.stats.distinct
    end

    test "the sender ends behind its message" do
      {_, r} = both("dies", [:sends_dies, :idle, :watches_takes])
      assert ends(r, :carol) == oks([{:boom, 1}, {:noproc, 1}])
      refute again?(r)
    end

    test "the sender is killed by a process of its node" do
      {_, r} =
        both("killed", [:sends, :kills, :takes], nodes: [a: [:alice, :bob], b: [:carol]])

      assert ends(r, :carol) == oks([1, :none])
      assert {:exit, :killed} in ends(r, :alice)
      refute again?(r)
    end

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

    test "... the timer that fires before the message is sent: a pass too" do
      r = wrong("timer", [:sends, :idle, :ticks], @never_again)
      assert r.kind == :pass
      assert ends(r, :carol) == oks([{1, :tick}])
    end

    test "a send goes first although a timer is due: the timer before the message" do
      r =
        wrong(
          "due",
          [:sends_later, :idle, :ticks_later],
          {~S|o.tag \in {"send", "cast"} /\ ~GlaSettles({})|, ~S|o.tag \in {"send", "cast"}|}
        )

      assert ends(r, :carol) == oks([{1, :tick}])
    end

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
  test "generated programs: the same verdict and the same ends of runs" do
    n = String.to_integer(System.get_env("GLA_FUZZ_RACE") || "6")
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "1")
    dir = Path.join(System.tmp_dir!(), "gla_fuzz_race_#{System.unique_integer([:positive])}")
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
        assert verdict in [:same, :bound], context
        {apart.terminals != nil, reduced, verdict}
      end

    compared = Enum.count(results, &elem(&1, 0))
    reduced = Enum.count(results, &(elem(&1, 1) != :apart))
    bound = Enum.count(results, &(elem(&1, 2) == :bound))

    IO.puts(
      "\nstraight-line programs, seed #{seed}: #{reduced} of #{n} with the steps together, " <>
        "#{bound} inconclusive together at the mailbox bound (the known case)"
    )

    assert compared * 2 > n, "not compared: #{n - compared} of #{n}"
    # (a comparison in which the steps together fell back to apart proves nothing)
    assert reduced * 2 >= n, "with the steps together: #{reduced} of #{n}"
  end

  # Programs with recursion (`GlaPlus.Fuzz.Race.grow/1`). Each entry is a
  # `{seed, program}` whose difference is known and kept to be looked at;
  # any other difference fails the test. None is known.
  @known_differences []

  # the comparison of the grown programs of a seed: the counts
  defp grown(seed, n, tag \\ "") do
    dir = Path.join(System.tmp_dir!(), "gla_grown_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    rs = Race.grown(seed, n, 2, dir, tag)
    differ = for %{verdict: {:differ, _}} = r <- rs, do: r

    %{
      n: n,
      results: rs,
      differ: differ,
      bound: Enum.count(rs, &(&1.verdict == :bound)),
      reduced: Enum.count(rs, &(&1.reduced != :apart))
    }
  end

  defp describe_difference(r),
    do:
      "seed #{r.seed}, program #{r.k}: #{inspect(r.verdict, limit: :infinity)}\n" <>
        "#{inspect(r.program, limit: :infinity)}\n#{r.source}"

  @grown_default 12

  @tag :race
  test "generated programs with recursion: apart and together agree" do
    n = String.to_integer(System.get_env("GLA_FUZZ_GROWN") || "#{@grown_default}")
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "1")
    c = grown(seed, n)

    IO.puts(
      "\ngrown programs, seed #{seed}: #{c.reduced} of #{n} with the steps together, " <>
        "#{c.bound} inconclusive together at the mailbox bound (the known case), " <>
        "#{length(c.differ)} differ"
    )

    unknown = for r <- c.differ, {r.seed, r.k} not in @known_differences, do: r
    assert unknown == [], Enum.map_join(unknown, "\n\n", &describe_difference/1)
    # (a comparison in which the steps together fell back to apart proves nothing)
    assert c.reduced * 2 >= n, "with the steps together: #{c.reduced} of #{n}"
  end

  # The generator has to be able to catch what it is for: with either
  # fix of step 131 taken out of a copy of the kernel, some program of
  # the default size differs (a pass together where apart finds the
  # crash). Not in `--only race`: a fixed seed, not the one of the day.
  for {bug, _} <- Race.old_kernels() do
    @tag :race_acceptance
    test "generated programs with recursion catch the old kernel: #{bug}" do
      c =
        Race.with_kernel(Race.old_kernels()[unquote(bug)], fn ->
          grown(1, @grown_default, "#{unquote(bug)}")
        end)

      IO.puts(
        "\nthe kernel without the fix #{unquote(bug)}: #{length(c.differ)} of #{c.n} grown programs differ" <>
          " (#{Enum.map_join(c.differ, ", ", & &1.k)}), #{c.reduced} with the steps together"
      )

      assert c.differ != [], "no grown program of seed 1 finds the old kernel #{unquote(bug)}"
    end
  end
end
