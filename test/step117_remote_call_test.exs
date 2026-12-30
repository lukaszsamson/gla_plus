defmodule GlaPlus.Step117RemoteCallTest do
  @moduledoc """
  `GenServer.call` to a server on another node, in the model and on two
  real nodes (`GlaPlus.TwoNodes`).

  The model has a call between nodes as gen:do_call/4 makes it: a
  monitor of the server whose reference is an alias of the caller, the
  request as a message on its way, the server's step, and the reply as a
  message on its way to the alias. What the nodes show has to be one of
  the model's outcomes, and where the model has one outcome it is the
  one written here.

  Compared with real nodes, each a few times:

    * the reply arrives; by pid, by `{name, node}`, by a `:global` name;
    * a name nobody has on the other node, a server that stops in the
      call, a server that is gone: `:noproc`, the server's reason,
      `:noproc`;
    * the server commits, takes the link away and replies: the caller
      has `{:nodedown, node}`, the server's state has the change, and
      the reply that is sent over the new link is dropped;
    * a caller that asks again after nodedown: counted twice;
    * the server's node stops while the caller waits: nodedown, and
      nodedown for a call while the node is down;
    * a call that times out, and its late reply, which is dropped
      (with a clock; and with no clock, where the call gives up at any
      moment: the nodes showed the reply only);
    * `:gen_statem.call` to a `gen_statem` that answers with
      `:gen_statem.reply/2`, with a reply action, and with two of them
      (the second is a stray message or is dropped);
    * a cast to a pid and to `{name, node}`;
    * a link that goes at any moment of the call (a race on real nodes:
      whatever they show is one of the model's three outcomes).

  In the model only: `auto_connect: false`, where the request is never
  sent (the nodes of the harness connect by themselves), and
  `async_signals`.

  Every check is exhaustive within its bounds (the default ones:
  mailboxes of 4, 3 processes started during a run; `asks_late` with
  `max_int: 400` and one call timeout).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, Scenario, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @trials 3
  @fixture "test/fixtures/remote_call.ex"

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_remote_call_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@fixture])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp scenario(name, left, right, opts) do
    Map.merge(
      %{
        name: "remote_call_" <> name,
        files: [@fixture],
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.RemoteCall, left, [{:pid, :bob}]},
          bob: {Fix.RemoteCall, right, [{:pid, :alice}]}
        ],
        keep_alive: [:alice, :bob],
        checks: [:one_outcome]
      },
      Map.new(opts)
    )
  end

  defp in_model(name, left, right, opts) do
    r = Check.run(scenario(name, left, right, opts), one_outcome_trace: false)

    assert (r.kind == :pass and r.exhaustive) or
             {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    {r, Enum.uniq(for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob}))}
  end

  @nodedown {:exit, {:nodedown, :right}}

  for {name, left, right, opts, expected} <- [
        {"reply", :asks, :serves, [], {{:ok, 1}, 1}},
        {"name", :asks_name, :serves, [], {{:ok, 1}, 1}},
        {"global", :asks_global, :serves_global, [], {{:ok, 1}, 1}},
        {"noproc", :asks_nobody, :serves_only, [expect_exit: [spawned1: :boom]],
         {{:exit, :noproc}, {:exit, :boom}, {:exit, :noproc}}},
        {"reply_lost", :asks_cut, :serves, [], {{:exit, {:nodedown, :right}}, 1, :nothing}},
        {"asks_again", :asks_again, :serves, [], {{:exit, {:nodedown, :right}}, {:ok, 2}, 2}},
        {"late_reply", :asks_late, :serves,
         [clock: :quiet, bounds: %{max_int: 2000, max_call_timeouts: 1}],
         {{:exit, :timeout}, :nothing, 1}},
        {"cast", :casts, :serves, [], {{:ok, 2}, 2}}
      ] do
    if name != "asks_again", do: @tag(:full)

    test "#{name}: one outcome, and the one two nodes show", %{dir: dir} do
      {_, outcomes} =
        in_model(unquote(name), unquote(left), unquote(right), unquote(Macro.escape(opts)))

      assert outcomes == [{{:ok, unquote(Macro.escape(expected))}, {:ok, :served}}]

      seen =
        for _ <- 1..@trials,
            do: RealRuns.two(dir, Fix.RemoteCall, unquote(left), unquote(right))

      assert Enum.uniq(seen) == outcomes
    end
  end

  @tag :full
  test "the server's node stops while the caller waits: nodedown", %{dir: dir} do
    {_, outcomes} = in_model("halt", :asks_halt, :serves, bounds: %{max_spawns: 2})

    assert outcomes == [{{:ok, {@nodedown, @nodedown, @nodedown}}, {:exit, :"$nodedown"}}]

    seen = for _ <- 1..@trials, do: RealRuns.two(dir, Fix.RemoteCall, :asks_halt, :serves)
    assert Enum.uniq(seen) == outcomes
  end

  # The link goes at any moment of the call. The three outcomes: the
  # reply arrived; nodedown and nothing counted (the request was lost,
  # or never sent over the link that went); nodedown and counted (the
  # request arrived, and the reply was lost or dropped).
  @race [
    {{:ok, {{:ok, 1}, 1}}, {:ok, :served}},
    {{:ok, {@nodedown, 0}}, {:ok, :served}},
    {{:ok, {@nodedown, 1}}, {:ok, :served}}
  ]

  for {name, left, right, opts} <- [
        {"race_caller_side", :asks_race, :serves, [bounds: %{max_spawns: 2}]},
        {"race_server_side", :asks_raced, :serves_cuts, []}
      ] do
    @tag :full
    test "#{name}: a link that goes at any moment of the call", %{dir: dir} do
      {r, outcomes} =
        in_model(unquote(name), unquote(left), unquote(right), unquote(Macro.escape(opts)))

      assert r.kind == :counterexample
      assert Enum.sort(outcomes) == Enum.sort(@race)

      seen =
        for _ <- 1..@trials,
            do: RealRuns.two(dir, Fix.RemoteCall, unquote(left), unquote(right))

      assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
    end
  end

  @tag :full
  test "a call with a time and no clock: it gives up at any moment, the late reply is dropped",
       %{dir: dir} do
    {r, outcomes} = in_model("soon", :asks_soon, :serves, bounds: %{max_call_timeouts: 1})
    assert r.kind == :counterexample

    assert Enum.sort(outcomes) ==
             Enum.sort([
               {{:ok, {{:ok, 1}, 1, :nothing}}, {:ok, :served}},
               # (the request was on its way when the counter was read)
               {{:ok, {{:exit, :timeout}, 0, :nothing}}, {:ok, :served}},
               {{:ok, {{:exit, :timeout}, 1, :nothing}}, {:ok, :served}}
             ])

    seen = for _ <- 1..@trials, do: RealRuns.two(dir, Fix.RemoteCall, :asks_soon, :serves)
    assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
  end

  @tag :full
  test "async_signals: the same outcomes with signals that are on their way" do
    for {name, left, right, opts, expected} <- [
          {"async_reply", :asks, :serves, [], {{:ok, 1}, 1}},
          {"async_noproc", :asks_nobody, :serves_only, [expect_exit: [spawned1: :boom]],
           {{:exit, :noproc}, {:exit, :boom}, {:exit, :noproc}}},
          {"async_reply_lost", :asks_cut, :serves, [], {@nodedown, 1, :nothing}}
        ] do
      {_, outcomes} = in_model(name, left, right, [async_signals: true] ++ opts)
      assert outcomes == [{{:ok, expected}, {:ok, :served}}]
    end
  end

  @tag :full
  test "auto_connect: false -- no link and none made: nodedown, and nothing is sent" do
    {_, outcomes} = in_model("apart", :asks_apart, :serves, auto_connect: false)
    assert outcomes == [{{:ok, {@nodedown, 0}}, {:ok, :served}}]

    # (with auto_connect the monitor makes the link, as on real nodes)
    {_, outcomes} = in_model("dials", :asks_apart, :serves, [])
    assert outcomes == [{{:ok, {{:ok, 1}, 1}}, {:ok, :served}}]
  end

  describe "a client that asks again after nodedown (examples/retry)" do
    test "an entry is added twice: at_most_once/1 has a counterexample" do
      r = Check.run(Scenario.load("examples/retry/retry.exs"))

      assert r.kind == :counterexample and r.property =~ "Example.LedgerLaws.at_most_once/1",
             Check.format(r)

      texts = Enum.map(r.trace, & &1.text)
      # the ledger handles the request twice, and between the two the
      # caller is told that the node is gone
      assert Enum.count(texts, &(&1 =~ "handle_call({:add, 10})")) == 2
      assert Enum.any?(texts, &(&1 =~ "disconnect(:bank)"))
      assert Enum.any?(texts, &(&1 =~ "the call exits with {{:nodedown, :bank}"))

      reconnect = Enum.find(r.trace, &(&1.text == "the nodes reconnect"))
      assert reconnect.proc == ~s("noproc")
      assert Check.format(r) =~ "[no process] the nodes reconnect"
    end

    test "with a request id the ledger adds it once: a pass" do
      r = Check.run(Scenario.load("examples/retry/retry_with_id.exs"))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end

  @tag :full
  test "an at-most-once property written here: the counter never passes 1" do
    # a counter on the right node, a caller on the left that asks again
    # after nodedown, and a process of its node that takes the link away
    r =
      Check.run(%{
        name: "remote_call_at_most_once",
        files: [@fixture],
        nodes: [left: [:alice, :carol], right: [:counter]],
        servers: [counter: {Fix.RemoteCall.Counter, 0}],
        clients: [
          alice: {Fix.RemoteCall, :insists, [{:pid, :counter}]},
          carol: {Fix.RemoteCall, :cuts, [{:pid, :counter}]}
        ],
        invariants: [{Fix.RemoteCall.Laws, :at_most_once}]
      })

    assert r.kind == :counterexample and r.property =~ "at_most_once", Check.format(r)

    # ... and a caller that does not ask again keeps it
    r =
      Check.run(%{
        name: "remote_call_once",
        files: [@fixture],
        nodes: [left: [:alice, :carol], right: [:counter]],
        servers: [counter: {Fix.RemoteCall.Counter, 0}],
        clients: [
          alice: {Fix.RemoteCall, :asks_once, [{:pid, :counter}]},
          carol: {Fix.RemoteCall, :cuts, [{:pid, :counter}]}
        ],
        invariants: [{Fix.RemoteCall.Laws, :at_most_once}]
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end

  @tag :full
  test "node_steps: :together falls back to apart when a call goes to another node" do
    apart = Check.run(scenario("steps_apart", :asks_race, :serves, bounds: %{max_spawns: 2}))

    r =
      Check.run(
        scenario("steps_together", :asks_race, :serves,
          bounds: %{max_spawns: 2},
          node_steps: :together
        )
      )

    assert r.stats.node_steps_first.why == "GlaNodeStepsOk", Check.format(r)
    assert {r.kind, r.property} == {apart.kind, apart.property}
    assert Enum.sort(r.terminals) == Enum.sort(apart.terminals)
    assert r.stats.distinct == apart.stats.distinct
  end

  @tag :full
  test "the result says what is assumed of a call between nodes" do
    r = Check.run(scenario("assumes", :asks, :serves, []))
    assert Enum.any?(r.assumptions, &(&1 =~ "to a server on another node"))

    # (not on one node)
    r =
      Check.run(%{
        name: "remote_call_one_node",
        files: [@fixture],
        servers: [counter: {Fix.RemoteCall.Counter, 0}],
        clients: [alice: {Fix.RemoteCall, :asks_once, [{:pid, :counter}]}]
      })

    assert r.kind == :pass, Check.format(r)
    refute Enum.any?(r.assumptions, &(&1 =~ "to a server on another node"))
  end

  @tag :full
  test ":gen_statem.call to a gen_statem on another node that answers with reply/2",
       %{dir: dir} do
    {_, outcomes} = in_model("gate", :asks_gate, :serves_gate, [])

    assert outcomes == [
             {{:ok,
               {1, {:exit, {:noproc, {:gen_statem, :call, [{:nobody, :right}, :inc, 5000]}}}}},
              {:ok, :served}}
           ]

    seen = for _ <- 1..@trials, do: RealRuns.two(dir, Fix.RemoteCall, :asks_gate, :serves_gate)
    assert Enum.uniq(seen) == outcomes
  end

  @tag :full
  test "a gen_statem that answers a caller on another node with a reply action", %{dir: dir} do
    {r, outcomes} = in_model("door", :asks_gate, :serves_door, [])

    assert outcomes == [
             {{:ok,
               {1, {:exit, {:noproc, {:gen_statem, :call, [{:nobody, :right}, :inc, 5000]}}}}},
              {:ok, :served}}
           ]

    # (the lines of a result are lines: none says false)
    refute Check.format(r) =~ ~r/^false$/m

    seen = for _ <- 1..@trials, do: RealRuns.two(dir, Fix.RemoteCall, :asks_gate, :serves_door)
    assert Enum.uniq(seen) == outcomes
  end

  # The call's alias ends when the call returns (demonitor): a second
  # reply that is already in the mailbox stays there as a message
  # {[:alias | ref], reply}; one that arrives later is dropped.
  @tag :full
  test "two reply actions to one call: the second is a stray message or is dropped",
       %{dir: dir} do
    stray? = fn x -> x == :nothing or match?({[:alias | _], :again}, x) end

    r = Check.run(scenario("twice", :asks_twice, :serves_twice, []))
    assert {r.kind, r.property} == {:counterexample, "one_outcome"}, Check.format(r)
    thirds = for %{alice: {:ok, {1, 2, third}}} <- r.terminals, do: third
    assert length(thirds) == length(r.terminals)
    assert :nothing in thirds and Enum.any?(thirds, &(&1 != :nothing))
    assert Enum.all?(thirds, stray?)

    for _ <- 1..@trials do
      assert {{:ok, {1, 2, third}}, {:ok, :served}} =
               RealRuns.two(dir, Fix.RemoteCall, :asks_twice, :serves_twice)

      assert stray?.(third)
    end

    # ... so a caller that waits for the second reply may wait for ever
    r = Check.run(scenario("waits", :asks_waits, :serves_twice, keep_alive: [:bob], checks: []))
    assert r.kind == :counterexample and r.property =~ "Deadlock", Check.format(r)
    assert List.last(r.trace).text =~ "receives a mail signal"
  end

  # (in the model only: on real nodes this is a race)
  @tag :full
  test "three nodes: a link that goes takes one caller's call, not the other's" do
    r =
      Check.run(%{
        name: "remote_call_three_nodes",
        files: [@fixture],
        nodes: [a: [:alice, :carol], b: [:bob], c: [:counter]],
        servers: [counter: {Fix.RemoteCall.Counter, 0}],
        clients: [
          alice: {Fix.RemoteCall, :asks_once, [{:pid, :counter}]},
          bob: {Fix.RemoteCall, :asks_once, [{:pid, :counter}]},
          carol: {Fix.RemoteCall, :cuts, [{:pid, :counter}]}
        ],
        checks: [:one_outcome]
      })

    assert {r.kind, r.property} == {:counterexample, "one_outcome"}, Check.format(r)
    down = {:ok, {:exit, {:nodedown, :c}}}

    # bob always has his reply; alice's request was lost (bob has 1) or
    # was handled before the link went (bob has 1 or 2)
    assert Enum.sort(Enum.uniq(for t <- r.terminals, do: {t.alice, t.bob})) == [
             {down, {:ok, {:ok, 1}}},
             {down, {:ok, {:ok, 2}}},
             {{:ok, {:ok, 1}}, {:ok, {:ok, 2}}},
             {{:ok, {:ok, 2}}, {:ok, {:ok, 1}}}
           ]
  end

  describe "a gen_statem with reply actions, and a link that goes" do
    defp door(name, asks) do
      Check.run(%{
        name: "remote_call_door_" <> name,
        files: [@fixture],
        nodes: [left: [:alice, :carol], right: [:door]],
        statems: [door: {Fix.RemoteCall.Door, :closed}],
        clients: [
          alice: {Fix.RemoteCall, asks, [{:pid, :door}]},
          carol: {Fix.RemoteCall, :cuts, [{:pid, :door}]}
        ],
        checks: [:one_outcome]
      })
    end

    @tag :full
    test "the reply is lost with the link: nodedown, or the reply" do
      r = door("once", :asks_once)
      assert {r.kind, r.property} == {:counterexample, "one_outcome"}, Check.format(r)

      assert Enum.sort(Enum.uniq(for t <- r.terminals, do: t.alice)) ==
               [{:ok, {:exit, {:nodedown, :right}}}, {:ok, {:ok, 1}}]
    end

    @tag :full
    test "a caller that asks again after nodedown is counted twice" do
      r = door("insists", :insists)
      assert {r.kind, r.property} == {:counterexample, "one_outcome"}, Check.format(r)

      assert Enum.sort(Enum.uniq(for t <- r.terminals, do: t.alice)) ==
               [{:ok, {:ok, 1}}, {:ok, {:ok, 2}}]
    end
  end
end
