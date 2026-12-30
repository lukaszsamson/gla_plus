defmodule GlaPlus.Step119LateLookupTest do
  @moduledoc """
  A name of another node (`{name, node}`) is looked up by that node when
  the signal arrives, not when it is sent: `send`, `GenServer.cast`,
  `GenServer.call` (its monitor and its request, each when it arrives)
  and `Process.monitor`. In the model and on real nodes
  (`GlaPlus.TwoNodes`, `GlaPlus.ThreeNodes`; fixture
  `test/fixtures/late_lookup.ex`).

  The tests whose result differs from the kernel before this step are
  the ones on three nodes: alice sends to a name on c and THEN tells
  bob, who tells carol, who takes the name. Looked up when alice sends,
  nobody has the name (one outcome: lost, `noproc`); looked up when the
  signal arrives, carol may have it. Real nodes show that outcome when
  a and c have no link yet (the signal waits for the link, the relay
  through b does not): see docs/STEP41.md, step 119, for the counts.

  What the nodes show has to be one of the model's outcomes; where the
  model has one outcome the nodes have to show it.

  Every check is exhaustive within its bounds (the default ones; the
  calls with a time have `clock: :quiet`, `max_int: 400` and one call
  timeout).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, ThreeNodes, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @trials 3
  @fixture "test/fixtures/late_lookup.ex"
  @line [{:a, :b}, {:b, :c}]
  @timed [clock: :quiet, bounds: %{max_int: 400, max_call_timeouts: 1}]

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_late_lookup_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@fixture])
    :ok = ThreeNodes.compile(dir, [])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp check(scenario) do
    r = Check.run(scenario, one_outcome_trace: false)

    assert (r.kind == :pass and r.exhaustive) or
             {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    r
  end

  defp two(name, left, right, opts) do
    r =
      check(
        Map.merge(
          %{
            name: "late_lookup_" <> name,
            files: [@fixture],
            nodes: [left: [:alice], right: [:bob]],
            clients: [
              alice: {Fix.LateLookup, left, [{:pid, :bob}]},
              bob: {Fix.LateLookup, right, [{:pid, :alice}]}
            ],
            keep_alive: [:alice, :bob],
            checks: [:one_outcome]
          },
          Map.new(opts)
        )
      )

    {r, Enum.sort(Enum.uniq(for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob})))}
  end

  defp three(name, [fa, fb, fc], opts) do
    r =
      check(
        Map.merge(
          %{
            name: "late_lookup_" <> name,
            files: [@fixture],
            nodes: [a: [:alice], b: [:bob], c: [:carol]],
            clients: [
              alice: {Fix.LateLookup, fa, [{:pid, :bob}, {:pid, :carol}]},
              bob: {Fix.LateLookup, fb, [{:pid, :alice}, {:pid, :carol}]},
              carol: {Fix.LateLookup, fc, [{:pid, :alice}, {:pid, :bob}]}
            ],
            keep_alive: [:alice, :bob, :carol],
            checks: [:one_outcome]
          },
          Map.new(opts)
        )
      )

    {r, Enum.sort(Enum.uniq(for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob, t.carol})))}
  end

  defp ok3(a, c), do: {{:ok, a}, {:ok, :relayed}, {:ok, c}}

  describe "three nodes: the name is taken after the signal was sent, and because of it" do
    # {name, the functions, the outcome the kernel had before step 119
    # (its only one), the outcomes that are there now beside it}
    for {name, funs, before, added} <- [
          # both hellos find carol, or the second only: never the first
          # only, and never in the other order
          {"send", [:sends, :relays, :takes_name], {:sent, []}, [{:sent, [2]}, {:sent, [1, 2]}]},
          {"cast", [:casts, :relays, :serves_on_go], {0, :served}, [{1, :served}]},
          {"monitor", [:watches, :relays, :boxes_on_go], {{{:box, :c}, :noproc}, :boxed},
           [{{{:box, :c}, :normal}, :boxed}]}
        ] do
      @tag :full
      test "#{name}: lost or noproc, and found (which the lookup at the send did not have)",
           %{dir: dir} do
        {a, c} = unquote(Macro.escape(before))
        before = ok3(a, c)
        added = for {a, c} <- unquote(Macro.escape(added)), do: ok3(a, c)

        for {tag, opts} <- [{"", []}, {"_line", [links: @line]}] do
          {r, outcomes} = three(unquote(name) <> tag, unquote(funs), opts)
          assert r.kind == :counterexample
          assert outcomes == Enum.sort([before | added])

          # on real nodes: with every link there the signal is ahead of
          # the relay; with no link between a and c it waits for one
          seen =
            for _ <- 1..@trials,
                do: RealRuns.three(dir, Fix.LateLookup, unquote(funs), opts)

          assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
        end
      end
    end

    @tag :full
    test "call: the monitor finds nobody and the request finds the server", %{dir: dir} do
      funs = [:asks, :relays, :serves_on_go]
      {r, outcomes} = three("call", funs, [])
      assert r.kind == :counterexample

      assert outcomes ==
               Enum.sort([
                 # the server was there when the monitor arrived
                 ok3({{:ok, 1}, 1}, :served),
                 # it was not, when the monitor and the request arrived
                 ok3({{:exit, :noproc}, 0}, :served),
                 # (new) it took the name between the two: the caller has
                 # noproc and the server has counted
                 ok3({{:exit, :noproc}, 1}, :served)
               ])

      for opts <- [[], [links: @line]] do
        seen = for _ <- 1..@trials, do: RealRuns.three(dir, Fix.LateLookup, funs, opts)
        assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
      end
    end

    test "no link between a and c and none made: the message is not sent" do
      {r, outcomes} =
        three("send_apart", [:sends, :relays_both, :takes_name],
          links: @line,
          auto_connect: false
        )

      assert r.kind == :pass
      assert outcomes == [ok3(:sent, [])]
    end

    @tag :full
    test "async_signals: the same outcomes" do
      {_, outcomes} = three("send_async", [:sends, :relays, :takes_name], async_signals: true)
      assert outcomes == Enum.sort(for l <- [[], [2], [1, 2]], do: ok3(:sent, l))

      {_, outcomes} =
        three("monitor_async", [:watches, :relays, :boxes_on_go], async_signals: true)

      assert outcomes ==
               Enum.sort(for why <- [:noproc, :normal], do: ok3({{:box, :c}, why}, :boxed))
    end
  end

  describe "two nodes, one outcome (controls)" do
    for {name, left, right, expected} <- [
          # the name is there first: both arrive, in their order
          {"after", :sends_after, :has_name, {:sent, [1, 2]}},
          # nobody has the name, ever
          {"never", :sends_now, :never_takes, {:sent, []}},
          # a monitor of a name, and a message to it behind the monitor
          {"monitor", :watches_named, :boxes, {{{:box, :right}, :normal}, :boxed}},
          {"monitor_nobody", :watches_nobody, :boxes, {{{:nobody, :right}, :noproc}, :boxed}},
          # the link goes while the monitor is on its way, or after
          {"monitor_cut", :watches_cut, :boxes, {{{:box, :right}, :noconnection}, :boxed}},
          # a monitor taken away at once: demonitor says that it was
          # there, and no DOWN message comes when the process ends
          {"demonitor", :unwatches, :boxes_tells, {{true, :nothing}, :boxed}}
        ] do
      if name not in ["demonitor"], do: @tag(:full)

      test "#{name}", %{dir: dir} do
        {a, b} = unquote(Macro.escape(expected))
        {r, outcomes} = two(unquote(name), unquote(left), unquote(right), [])
        assert r.kind == :pass
        assert outcomes == [{{:ok, a}, {:ok, b}}]

        seen =
          for _ <- 1..@trials,
              do: RealRuns.two(dir, Fix.LateLookup, unquote(left), unquote(right))

        assert Enum.uniq(seen) == outcomes
      end
    end

    @tag :full
    test "the node stops while the monitor is on its way, or after: noconnection", %{dir: dir} do
      {_, outcomes} = two("monitor_halt", :watches_halt, :boxes, [])
      down = {:ok, {{:box, :right}, :noconnection}}
      # (bob has returned, or the stop was first)
      assert outcomes == [{down, {:exit, :"$nodedown"}}, {down, {:ok, :boxed}}]

      seen = for _ <- 1..@trials, do: RealRuns.two(dir, Fix.LateLookup, :watches_halt, :boxes)
      assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
    end

    test "async_signals: a monitor of a name" do
      {_, outcomes} = two("monitor_async", :watches_named, :boxes, async_signals: true)
      assert outcomes == [{{:ok, {{:box, :right}, :normal}}, {:ok, :boxed}}]
    end
  end

  describe "two nodes, races" do
    @tag :full
    test "sent and taken at any moment: none, the second, or both in their order", %{dir: dir} do
      {r, outcomes} = two("now", :sends_now, :takes_name_now, [])
      assert r.kind == :counterexample
      assert outcomes == Enum.sort(for l <- [[], [2], [1, 2]], do: {{:ok, :sent}, {:ok, l}})

      seen =
        for _ <- 1..@trials, do: RealRuns.two(dir, Fix.LateLookup, :sends_now, :takes_name_now)

      assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
    end

    @tag :full
    test "the monitor of a name nobody has, and the link goes: noproc, or noconnection when its answer was on its way",
         %{dir: dir} do
      {_, outcomes} = two("monitor_nobody_cut", :watches_nobody_cut, :boxes, [])

      assert outcomes ==
               Enum.sort(
                 for why <- [:noproc, :noconnection],
                     do: {{:ok, {{:nobody, :right}, why}}, {:ok, :boxed}}
               )

      seen =
        for _ <- 1..@trials,
            do: RealRuns.two(dir, Fix.LateLookup, :watches_nobody_cut, :boxes)

      assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
    end

    @tag :full
    test "the name goes from one server to another while a call is made", %{dir: dir} do
      {_, outcomes} = two("moving", :asks_moving, :moves, @timed)
      moved = fn reply, counts -> {{:ok, {reply, counts}}, {:ok, :moved}} end

      assert outcomes ==
               Enum.sort([
                 # monitor and request find the first server; the second
                 moved.({:ok, 1}, {1, 100}),
                 # (the monitor may have found the first)
                 moved.({:ok, 101}, {0, 101}),
                 # both find nobody (or the request is still on its way
                 # when the counters are read)
                 moved.({:exit, :noproc}, {0, 100}),
                 # (new) the monitor finds nobody, the request the second
                 moved.({:exit, :noproc}, {0, 101}),
                 # (new) the monitor finds the first, the request nobody:
                 # nothing ends the call but its time
                 moved.({:exit, :timeout}, {0, 100})
               ])

      seen = for _ <- 1..@trials, do: RealRuns.two(dir, Fix.LateLookup, :asks_moving, :moves)
      assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
    end

    @tag :full
    test "the server is killed and a new one takes the name while a call is made", %{dir: dir} do
      opts = @timed ++ [expect_exit: [spawned1: :killed]]
      restarted = fn reply, count -> {{:ok, {reply, count}}, {:ok, :restarted}} end

      all =
        Enum.sort([
          restarted.({:ok, 1}, 100),
          restarted.({:ok, 101}, 101),
          restarted.({:exit, :killed}, 100),
          restarted.({:exit, :noproc}, 100),
          # (new) the monitor arrives when the first is gone and the
          # second is not there yet, the request when it is
          restarted.({:exit, :noproc}, 101),
          # The monitor finds the first server and the request the second:
          # the first ends while the request is on its way. (With
          # async_signals only until step 126, whose test has it on real
          # nodes.)
          restarted.({:exit, :killed}, 101)
        ])

      {_, outcomes} = two("restart", :asks_restarted, :restarts, opts)
      assert outcomes == all

      {_, outcomes} =
        two("restart_async", :asks_restarted, :restarts, [async_signals: true] ++ opts)

      assert outcomes == all

      seen =
        for _ <- 1..@trials, do: RealRuns.two(dir, Fix.LateLookup, :asks_restarted, :restarts)

      assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
    end
  end

  # Until step 123 such a run failed GlaNodeStepsOk and was checked again
  # with the steps apart (test/step123_named_together_test.exs has more).
  @tag :full
  test "node_steps: :together with a signal to a name of another node: the ends of the steps apart" do
    {apart, _} = two("steps_apart", :sends_now, :takes_name_now, [])
    {r, _} = two("steps_together", :sends_now, :takes_name_now, node_steps: :together)

    assert r.stats[:node_steps_first] == nil, Check.format(r)
    assert Enum.any?(r.assumptions, &String.starts_with?(&1, "node_steps: :together"))
    assert {r.kind, r.property} == {apart.kind, apart.property}
    assert Enum.sort(r.terminals) == Enum.sort(apart.terminals)
    assert r.stats.distinct <= apart.stats.distinct
  end

  @tag :full
  test "the result says when a name of another node is looked up" do
    {r, _} = two("assumes", :sends_after, :has_name, [])
    delivery = Enum.find(r.assumptions, &String.starts_with?(&1, "delivery:"))
    assert delivery =~ "looked up by that node when the signal arrives"
    refute delivery =~ "not when it arrives"

    {r, _} = two("assumes_call", :asks_moving, :moves, @timed)
    calls = Enum.find(r.assumptions, &(&1 =~ "to a server on another node"))
    assert calls =~ "looked up when the monitor arrives and again when the request arrives"
  end
end
