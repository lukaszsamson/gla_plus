defmodule GlaPlus.Step147ReplayMembershipTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000
  @fix Fix.ReplayMembership
  @runs String.to_integer(System.get_env("GLA_REPLAY_RUNS", "1"))

  defp replay(left, right, who, value) do
    replay(%{
      name: "replay_membership_#{left}_#{right}",
      files: ["test/fixtures/replay_membership.ex"],
      nodes: [left: [:alice], right: [:bob]],
      keep_alive: [:alice, :bob],
      clients: [alice: {@fix, left, [{:pid, :bob}]}, bob: {@fix, right, [{:pid, :alice}]}],
      bounds: %{max_spawns: 2},
      finally: [{@fix, :not_this, [who, value]}]
    })
  end

  defp replay(opts) do
    scenario = Scenario.new(opts)
    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "Fix.ReplayMembership.not_this/3", Check.format(r)
    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario))

    for _ <- 1..@runs do
      {out, status} = System.cmd("elixir", [Path.expand(path)], stderr_to_stdout: true)
      assert {status, List.last(String.split(out, "\n", trim: true))} == {0, "REPRODUCED"}, out
    end
  end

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

  test "the remote rival's reply is ahead of the loser's rollback" do
    replay(:both, :remote_rival, :bob, true)
  end

  test "the first read can precede peer discovery" do
    replay(:owner, :reader, :bob, false)
  end

  test "a named scope propagates a join before a read" do
    replay(:owner, :reader, :bob, true)
  end

  test "set and release on two nodes" do
    replay(:lock, :idle, :alice, {true, true})
  end

  test "a transaction runs the callback while holding a remote lock" do
    replay(:transaction, :idle, :alice, :held)
  end

  test "a remote refusal rolls back the local grant" do
    replay(:contend, :reserve, :alice, true)
  end

  test "default lock sites" do
    replay(:default_lock, :idle, :alice, true)
  end

  test "a disconnected lock server is omitted" do
    replay(:attempt, :cut, :alice, true)
  end

  test "a server can grant the lock and then lose its connection" do
    replay(:granted, :cut_after_grant, :alice, {true, []})
  end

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

  test "the default scope and a list of members" do
    replay(:local, :idle, :alice, {[:workers], true, :ok})
  end

  test "which_groups follows the order of the installed OTP" do
    {:ok, scope} = :pg.start_link(__MODULE__)
    :ok = :pg.join(__MODULE__, :workers, self())
    :ok = :pg.join(__MODULE__, :clients, self())
    groups = :pg.which_groups(__MODULE__)
    GenServer.stop(scope)
    replay(:groups, :idle, :alice, groups)
  end

  test "a scope can handle a join after a later message reaches another process" do
    replay(:publish, :listen, :bob, false)
  end
end
