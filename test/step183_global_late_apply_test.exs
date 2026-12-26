defmodule GlaPlus.Step183GlobalLateApplyTest do
  @moduledoc """
  A connection that ends while the name servers of `:global` exchange
  their names over it (test/fixtures/global_late.ex). A name server that
  has the other one's last message in its mailbox by then applies the
  names before it handles its nodedown, and monitors their processes,
  which connects the nodes again. The model dropped that message, and
  passed programs in which a name that was given up comes back.

  What real name servers do at each point of the exchange is in
  docs/STEP41.md, step 183, and in test/support/probes/global.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: timeout(240_000)
  @fix Fix.GlobalLate
  @file_ "test/fixtures/global_late.ex"

  defp two(name, fun, opts) do
    Map.merge(
      %{
        name: "global_late_" <> name,
        files: [@file_],
        nodes: [a: [:alice], c: [:carol]],
        clients: [alice: {@fix, fun, [{:pid, :carol}]}, carol: {@fix, :idle, []}],
        keep_alive: [:alice, :carol]
      },
      Map.new(opts)
    )
  end

  # (the exhaustive check of this does not end in five minutes)
  defp three(seed) do
    %{
      name: "global_late_three",
      files: [@file_],
      nodes: [a: [:alice], b: [:bob, :owner], c: [:carol]],
      clients: [
        alice: {@fix, :moves, [{:pid, :bob}, {:pid, :carol}]},
        bob: {@fix, :takes, [{:pid, :owner}]},
        owner: {@fix, :idle, []},
        carol: {@fix, :idle, []}
      ],
      connect_all: true,
      keep_alive: [:alice, :bob, :carol, :owner],
      clock: :quiet,
      bounds: %{max_int: 4001, max_timer_fires: 1},
      expect_exit: [owner: :killed],
      checks: [],
      finally: [{@fix, :owner_lives}],
      search: {:random, runs: 20_000, depth: 200, seed: seed}
    }
  end

  defp script(r, scenario) do
    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, Scenario.new(scenario)))
    Path.expand(path)
  end

  @late ~r/on :?c applies the exchanged names, which it had/

  test "a name that was given up while the nodes are apart comes back" do
    scenario = two("two", :gives_up, finally: [{@fix, :stays_gone}])
    r = Check.run(scenario)

    # (it passed, with 600 states)
    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "Fix.GlobalLate.stays_gone/1"
    assert Enum.any?(r.trace, &(&1.text =~ @late))

    assert reproduced(script(r, scenario)) =~ ~s(alice: {:ok, {:"$pid", :alice}})
  end

  test "it stays gone when the names have been exchanged to the end" do
    r = Check.run(two("control", :gives_up_connected, finally: [{@fix, :stays_gone}]))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end

  test "the process of a third node that has taken the name since is killed" do
    r = Check.run(three(1))
    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "Fix.GlobalLate.owner_lives/1"
    assert Enum.any?(r.trace, &(&1.text =~ @late))
  end

  # Whether the message is there when the connection ends is not known.
  @tag :full
  test "both ends are there: it comes back, or it does not" do
    r = Check.run(two("ends", :gives_up, checks: [:one_outcome]))
    assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

    assert r.terminals |> Enum.map(& &1.alice) |> Enum.sort() ==
             [{:ok, :undefined}, {:ok, {:pid, "alice"}}]
  end

  @tag :full
  test "a changed script does not get there" do
    scenario = two("changed", :gives_up, finally: [{@fix, :stays_gone}])
    path = script(Check.run(scenario), scenario)

    # the server has the names in front of the end of the connection
    could_not(
      drop(path, "not_late.exs", @late),
      ~r/the exchanged names before it|the name server of c/
    )

    # the other server has not got them
    could_not(
      change(path, "both.exs", "keeps: [c: :a]", "keeps: []"),
      ~r/the exchanged names before it|the name server of a/
    )

    not_reproduced(
      change(
        path,
        "end.exs",
        ~s(alice: {:ok, {:"$pid", :alice}}),
        "alice: {:ok, :undefined}"
      )
    )
  end

  # Every trace of these seeds that becomes a script has to show the kill:
  # COULD NOT REPLAY is a failure here. (Until step 187 the test took the
  # first seed with a script. Scripts of others did not get to the end:
  # the model had steps that name servers never take, and the script left
  # the order of others to chance. The trace of a seed can change with the
  # kernel: since step 188 that of 19 gets no script.)
  @scripts [9, 13, 15, 17, 29, 35, 37, 38, 44, 47, 56]
  # What the script does not force, it says. {seed, reason}
  @refused [
    {25, ~r/a global name is registered or removed while a registration or an exchange of names/},
    {50, ~r/b and c exchange names, and both list a third node/}
  ]

  @tag :full
  test "the kill on real nodes, for every trace that becomes a script" do
    run = fn seed ->
      scenario = Map.update!(three(seed), :name, &"#{&1}_#{seed}")
      r = Check.run(scenario)
      assert r.kind == :counterexample, Check.format(r)
      {r, scenario}
    end

    for {seed, reason} <- @refused do
      {r, scenario} = run.(seed)
      e = assert_raise ArgumentError, fn -> script(r, scenario) end
      assert Exception.message(e) =~ ~r/^cannot replay this trace: step \d+: /, "seed #{seed}"
      assert Exception.message(e) =~ reason, "seed #{seed}"
    end

    @scripts
    |> Task.async_stream(
      fn seed ->
        {r, scenario} = run.(seed)
        out = reproduced(script(r, scenario))
        assert out =~ "bob: {:ok, :yes}", "seed #{seed}"
        assert out =~ "owner: {:exit, :killed}" or out =~ "[owner] killed", "seed #{seed}"
      end,
      # During stress each seed already runs several copies of its script.
      max_concurrency: if(System.get_env("GLA_REPLAY_JOBS"), do: 1, else: 3),
      timeout: :infinity
    )
    |> Enum.each(&assert(match?({:ok, _}, &1)))
  end
end
