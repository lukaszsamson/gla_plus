defmodule GlaPlus.Step147ReplayMembershipTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: timeout(600_000)
  @fix Fix.ReplayMembership

  defp replay(left, right, who, value), do: replay(pair_(left, right, who, value))

  defp pair_(left, right, who, value) do
    %{
      name: "replay_membership_#{left}_#{right}",
      files: ["test/fixtures/replay_membership.ex"],
      nodes: [left: [:alice], right: [:bob]],
      keep_alive: [:alice, :bob],
      clients: [alice: {@fix, left, [{:pid, :bob}]}, bob: {@fix, right, [{:pid, :alice}]}],
      bounds: %{max_spawns: 2},
      finally: [{@fix, :not_this, [who, value]}]
    }
  end

  defp replay(opts), do: reproduced(script(opts))

  defp counterexample(opts) do
    scenario = Scenario.new(opts)
    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)
    {r, scenario}
  end

  defp script(opts) do
    {r, scenario} = counterexample(opts)
    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario))
    Path.expand(path)
  end

  defp refused(opts, reason) do
    {r, scenario} = counterexample(opts)
    assert_raise ArgumentError, reason, fn -> Replay.script(r, scenario) end
  end

  @controls Fix.ReplayControls

  defp control(left, right, law) do
    %{
      name: "replay_controls_#{left}_#{right}",
      files: ["test/fixtures/replay_controls.ex"],
      nodes: [left: [:alice], right: [:bob]],
      keep_alive: [:alice, :bob],
      clients: [
        alice: {@controls, left, [{:pid, :bob}]},
        bob: {@controls, right, [{:pid, :alice}]}
      ],
      bounds: %{max_spawns: 2},
      finally: [law]
    }
  end

  defp this(who, value), do: {@controls, :not_this, [who, value]}

  describe "two callers ask both lock servers for one resource" do
    # Each server refuses the caller of the other node. A request is on
    # the connection ahead of the other server's reply, and reaches its
    # server with it.
    @tag :full
    test "both are refused" do
      path = script(control(:grab, :grab, {@controls, :not_both, [false, false]}))
      assert File.read!(path) =~ "release: [:bob]"
      out = reproduced(path)
      assert out =~ "alice: {:ok, false}" and out =~ "bob: {:ok, false}"

      # another program: one site each
      text =
        ":global.set_lock({:res, self()}, [node(), node(peer)], 0)\n  end\n\n  # ---- the holder"

      dir =
        changed_program(
          path,
          "test/fixtures/replay_controls.ex",
          text,
          String.replace(text, "[node(), node(peer)]", "[node()]")
        )

      could_not(path, ~r//, dir)
      # another end
      not_reproduced(change(path, "ends.exs", "bob: {:ok, false}", "bob: {:ok, true}"))
      # a reply that the server did not give
      bad = change_step(path, "reply.exs", ~r/\[bob\] gl_reply/, "left: false", "left: true")

      could_not(
        bad,
        ~r/bob, gl_reply: \[%\{left: false, right: true\}\], not \[%\{left: true, right: true\}\]/
      )
    end

    @tag :full
    test "one of them wins" do
      reproduced(script(control(:grab, :grab, {@controls, :not_both, [true, false]})))
    end
  end

  describe "a lock whose holder is on a node that is cut off" do
    test "is given up at once by a real server: no script for a refusal after the cut" do
      refused(
        control(:hold_remote, :cut_then_ask, this(:bob, false)),
        ~r/cannot replay this trace: step \d+: bob asks the lock server of right for :res, which the trace still has held by alice.*a node tells its processes at once that a connection has ended/
      )
    end

    @tag :full
    test "and the request that is granted after it is replayed" do
      reproduced(script(control(:hold_remote, :cut_then_ask, this(:bob, true))))
    end
  end

  test "a lock that is asked for again gets no script, in plain words" do
    refused(
      control(:hold_local, :retry, this(:bob, false)),
      ~r/cannot replay this trace: step \d+: .*a :global lock that is asked for again after a refusal is not replayed/
    )
  end

  describe "pg: the connection to a node with members ends" do
    # The scope is told at once and forgets the members at a step of its
    # own: a read before that still finds them. The script suspends the
    # scope before the cut.
    @tag :full
    test "a read after the cut still finds the member" do
      path = script(control(:owner, :reader_cut, this(:bob, {true, true})))
      assert reproduced(path) =~ "bob: {:ok, {true, true}}"
      # without that, the real scope has forgotten the member at once
      bad = change(path, "no_pause.exs", "pause: [:spawned2]", "pause: []")
      could_not(bad, ~r/bob, pg_members: \[\], not/)
    end

    @tag :full
    test "a read after the scope has handled it does not" do
      assert reproduced(script(control(:owner, :reader_cut, this(:bob, {true, false})))) =~
               "bob: {:ok, {true, false}}"
    end

    test "a join of the scope's node makes it handle the cut: no script for a read that still finds the member" do
      refused(
        control(:owner, :reader_joins, this(:bob, {true, true})),
        ~r/cannot replay this trace: step \d+: bob reads the members of the scope :team on right. On real nodes that scope has handled what it was told of left since step \d+/
      )
    end
  end

  describe "pg: a join on the connection before a message" do
    @tag :full
    test "the scope is suspended, and a read does not find the member yet" do
      assert reproduced(script(control(:publishes_twice, :listens, this(:bob, {true, false})))) =~
               "bob: {:ok, {true, false}}"
    end

    test "a join of the scope's node makes it handle the update: no script" do
      refused(
        control(:publishes_twice, :listens_joins, this(:bob, {true, false})),
        ~r/cannot replay this trace: step \d+: bob reads the members of the scope :team on right. On real nodes that scope has handled/
      )
    end
  end

  describe "controls" do
    @tag :full
    test "locks: another program, another end, another reply" do
      path =
        script(
          Map.put(pair_(:contend, :reserve, :alice, true), :name, "replay_membership_contend_c")
        )

      text = "false = :global.set_lock({:key, self()}, [node() | Node.list()], 0)"

      dir =
        changed_program(
          path,
          "test/fixtures/replay_membership.ex",
          text,
          String.replace(text, "[node() | Node.list()]", "[node()]")
        )

      could_not(path, ~r//, dir)
      not_reproduced(change(path, "ends.exs", "alice: {:ok, true}", "alice: {:ok, false}"))
      bad = change_step(path, "reply.exs", ~r/\[alice\] gl_reply/, "right: false", "right: true")
      could_not(bad, ~r/alice, gl_reply: /)
    end

    @tag :full
    test "pg: another program, another end, another read, another membership" do
      path = script(Map.put(pair_(:owner, :reader, :bob, true), :name, "replay_membership_pg_c"))
      text = "seen = :pg.get_members(:team, :workers)"

      dir =
        changed_program(
          path,
          "test/fixtures/replay_membership.ex",
          text,
          String.replace(text, ":workers", ":nobody")
        )

      could_not(path, ~r/bob, pg_members: /, dir)
      not_reproduced(change(path, "ends.exs", "bob: {:ok, true}", "bob: {:ok, false}"))
      read = ~r/\[bob\] .*pg_members/

      could_not(
        change_step(path, "read.exs", read, ~s(answer: ["$pid": :alice]), "answer: []"),
        ~r/bob, pg_members: /
      )

      sync = ~r/the scope receives a peer membership update/

      bad =
        change_step(
          path,
          "members.exs",
          sync,
          ~s(groups: %{workers: ["$pid": :alice]}),
          ~s(groups: %{workers: ["$pid": :bob]})
        )

      could_not(bad, ~r/pg membership: /)
    end

    @tag :full
    test "a local decision that waits: decided before the rival asks" do
      path =
        script(%{
          name: "replay_membership_delayed_c",
          files: ["test/fixtures/replay_membership.ex"],
          nodes: [left: [:alice, :carol], right: [:bob]],
          keep_alive: [:alice, :bob, :carol],
          clients: [
            alice: {@fix, :both, [{:pid, :bob}]},
            bob: {@fix, :overtake, [{:pid, :carol}]},
            carol: {@fix, :local_rival, []}
          ],
          finally: [{@fix, :not_this, [:carol, true]}]
        })

      local = ~r/\[alice\] the lock server on :left handles the request/
      bad = move_before(path, "early.exs", local, ~r/\[carol\] receive takes :go/)
      could_not(bad, ~r/local lock: false, not true/)
      not_reproduced(change(path, "ends.exs", "carol: {:ok, true}", "carol: {:ok, false}"))
    end

    @tag :full
    test "pg discovery that waits: the update before the first read" do
      path =
        script(
          Map.put(pair_(:owner, :reader, :bob, false), :name, "replay_membership_discovery_c")
        )

      sync = ~r/the scope receives a peer membership update/
      bad = move_before(path, "early.exs", sync, ~r/\[bob\] .*pg_members/)
      could_not(bad, ~r/bob, pg_members: .*, not \[\]/)
      not_reproduced(change(path, "ends.exs", "bob: {:ok, false}", "bob: {:ok, true}"))
    end
  end

  @tag :full
  test "a competing request wins while the local decision is pending" do
    replay(%{
      name: "replay_membership_delayed_lock",
      files: ["test/fixtures/replay_membership.ex"],
      nodes: [left: [:alice, :carol], right: [:bob]],
      keep_alive: [:alice, :bob, :carol],
      clients: [
        alice: {@fix, :both, [{:pid, :bob}]},
        bob: {@fix, :overtake, [{:pid, :carol}]},
        carol: {@fix, :local_rival, []}
      ],
      finally: [{@fix, :not_this, [:carol, true]}]
    })
  end

  @tag :full
  test "the remote rival's reply is ahead of the loser's rollback" do
    replay(:both, :remote_rival, :bob, true)
  end

  @tag :full
  test "the first read can precede peer discovery" do
    replay(:owner, :reader, :bob, false)
  end

  @tag :full
  test "a named scope propagates a join before a read" do
    replay(:owner, :reader, :bob, true)
  end

  @tag :full
  test "set and release on two nodes" do
    replay(:lock, :idle, :alice, {true, true})
  end

  @tag :full
  test "a transaction runs the callback while holding a remote lock" do
    replay(:transaction, :idle, :alice, :held)
  end

  @tag :full
  test "a remote refusal rolls back the local grant" do
    replay(:contend, :reserve, :alice, true)
  end

  @tag :full
  test "default lock sites" do
    replay(:default_lock, :idle, :alice, true)
  end

  @tag :full
  test "a disconnected lock server is omitted" do
    replay(:attempt, :cut, :alice, true)
  end

  @tag :full
  test "a server can grant the lock and then lose its connection" do
    replay(:granted, :cut_after_grant, :alice, {true, []})
  end

  @tag :full
  test "a transaction across two remote servers" do
    replay(%{
      name: "replay_membership_three",
      files: ["test/fixtures/replay_membership.ex"],
      nodes: [left: [:alice], right: [:bob], third: [:carol]],
      keep_alive: [:alice, :bob, :carol],
      clients: [
        alice: {@fix, :three, [{:pid, :bob}, {:pid, :carol}]},
        bob: {@fix, :idle, [nil]},
        carol: {@fix, :idle, [nil]}
      ],
      finally: [{@fix, :not_this, [:alice, :inside]}]
    })
  end

  @tag :full
  test "the default scope and a list of members" do
    replay(:local, :idle, :alice, {[:workers], true, :ok})
  end

  @tag :full
  test "which_groups follows the order of the installed OTP" do
    {:ok, scope} = :pg.start_link(__MODULE__)
    :ok = :pg.join(__MODULE__, :workers, self())
    :ok = :pg.join(__MODULE__, :clients, self())
    groups = :pg.which_groups(__MODULE__)
    GenServer.stop(scope)
    replay(:groups, :idle, :alice, groups)
  end

  @tag :full
  test "a scope can handle a join after a later message reaches another process" do
    replay(:publish, :listen, :bob, false)
  end
end
