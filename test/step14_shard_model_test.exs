defmodule GlaPlus.Step14ShardModelTest do
  @moduledoc """
  Three UNMODIFIED `Phoenix.Tracker.Shard` processes in the model
  (phoenix_pubsub 8ebb24e, compiled from its BEAM files), with a model of
  Phoenix.PubSub written in Elixir and stubs for timers and links
  (test/fixtures/shard_model.ex, scenarios/shard_t1.exs).

  The properties read the shards' own state and ETS tables
  (scenarios/shard_props.tla). A terminal observation is
  {keys listed by observer, peer, owner; clocks equal?; diffs add up?;
  pid index adds up?}.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Scenario, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 3_600_000

  @complete ~s({{["k", "peer-own"], ["k", "peer-own"], ["k", "peer-own"]}, true, true, true})
  @lost ~s({{["peer-own"], ["k", "peer-own"], ["k", "peer-own"]}, true, false, true})
  @stale ~s({{["k", "peer-own"], ["k", "peer-own"], ["k", "peer-own"]}, true, false, false})

  setup_all do
    {:ok, ebin: Upstream.ebin(:phoenix_pubsub)}
  end

  defp run(name, ebin, sequence, variant) do
    r =
      Check.run(%{
        Scenario.load("scenarios/shard_t1.exs")
        | name: name,
          ebin: [ebin],
          clients: [driver: {Fix.ShardDriver, sequence, [variant, 2]}],
          # the driver tracks presences under its own pid and stands for
          # a process that stays alive
          keep_alive: [:driver]
      })

    {r, GlaPlus.ModelCase.terminals(r)}
  end

  test "upstream: the checker finds the order of two acks that loses a live presence", %{
    ebin: ebin
  } do
    {r, outcomes} = run("shard_t1", ebin, :t1, :retrack)

    assert r.kind == :counterexample, Check.format(r)
    assert r.property in ["NoSilentDivergence", "NotificationsMatchState"]
    # the same script ends either way, depending on the schedule alone
    assert outcomes == Enum.sort([@complete, @lost])

    # what was replaced by a stub is part of the result
    assert Enum.any?(r.assumptions, &(&1 =~ "Phoenix.PubSub.broadcast_from!/4 is replaced"))
  end

  test "with both changes to State.merge/3 the same scenario has one outcome" do
    {r, outcomes} = run("shard_t1_fix", Upstream.keep_higher_and_report_ebin(), :t1, :retrack)
    assert r.kind == :pass, Check.format(r)
    assert outcomes == [@complete]
  end

  @tag :slow
  test "Tracker.update variant: the same", %{ebin: ebin} do
    {r, outcomes} = run("shard_t1_update", ebin, :t1, :update)
    assert r.kind == :counterexample
    assert outcomes == Enum.sort([@complete, @lost])

    {r, outcomes} =
      run("shard_t1_update_fix", Upstream.keep_higher_and_report_ebin(), :t1, :update)

    assert r.kind == :pass, Check.format(r)
    assert outcomes == [@complete]
  end

  @tag :slow
  test "stale notification: every schedule of upstream ends with diffs that do not add up", %{
    ebin: ebin
  } do
    for variant <- [:retrack, :update] do
      {r, outcomes} = run("shard_stale_#{variant}", ebin, :stale, variant)
      assert r.kind == :counterexample
      assert r.property in ["NotificationsMatchState", "PidIndexMatchesValues"]
      assert outcomes == [@stale]
    end
  end

  @tag :slow
  test "stale notification: keeping the higher clock alone does not help, both changes do" do
    {r, outcomes} = run("shard_stale_keep", Upstream.keep_higher_clock_ebin(), :stale, :retrack)
    assert r.kind == :counterexample
    assert outcomes == [@stale]

    {r, outcomes} =
      run("shard_stale_fix", Upstream.keep_higher_and_report_ebin(), :stale, :retrack)

    assert r.kind == :pass, Check.format(r)
    assert outcomes == [@complete]
  end
end
