defmodule GlaPlus.Step8TrackerRaceTest do
  @moduledoc """
  The Phoenix.Tracker finding (T1) as a concurrent scenario: three replica
  processes around the unmodified `Phoenix.Tracker.State` of phoenix_pubsub
  79d97f0. The scenario scripts the heartbeat loss; the order in which the
  observer handles the two transfer acks is left to the model checker.
  """
  use ExUnit.Case, async: false
  import GlaPlus.ModelCase
  alias GlaPlus.{Check, Scenario, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 1_800_000

  setup_all do
    {:ok, ebin: Upstream.ebin(:phoenix_pubsub)}
  end

  test "upstream: a node ends up not listing a live presence, and the checker finds the ack order" do
    r = Check.run(Scenario.load("scenarios/tracker_t1.exs"))

    assert r.kind == :counterexample
    assert r.property == "ObserverListsLivePresence"
    # both outcomes exist; which one happens is the race
    assert terminals(r) == [~s(["k", "peer-own"]), ~s(["peer-own"])]

    acks =
      r.trace
      |> Enum.with_index()
      |> Enum.filter(fn {s, _} -> s.text =~ "casts {:transfer_ack" end)

    assert [{%{proc: "peer"}, first}, {%{proc: "owner"}, second}] = acks
    assert first < second

    final = List.last(r.trace)
    assert final.proc == "driver"
    assert final.text =~ ~s(returns {[:peer, :owner], ["peer-own"], ["k"]})
  end

  test "with the 'keep the higher clock' change to merge/3, this scenario converges" do
    ebin = Upstream.keep_higher_clock_ebin()

    scenario = %{
      Scenario.load("scenarios/tracker_t1.exs")
      | name: "tracker_t1_keep_higher_clock",
        ebin: [ebin]
    }

    r = Check.run(scenario)

    assert r.kind == :pass, Check.format(r)
    assert terminals(r) == [~s(["k", "peer-own"])]
  end

  describe "Tracker.update variant" do
    defp update_scenario(name, ebin) do
      %{
        Scenario.load("scenarios/tracker_t1.exs")
        | name: name,
          ebin: [ebin],
          clients: [
            driver:
              {Fix.TrackerDriver, :t1, [{:pid, :owner}, {:pid, :peer}, {:pid, :obs}, :update]}
          ]
      }
    end

    test "upstream: the same loss, found by the checker", %{ebin: ebin} do
      r = Check.run(update_scenario("tracker_t1_update", ebin))
      assert r.kind == :counterexample and r.property == "ObserverListsLivePresence"
      assert terminals(r) == [~s(["k", "peer-own"]), ~s(["peer-own"])]
    end

    test "with the 'keep the higher clock' change it converges" do
      r =
        Check.run(
          update_scenario(
            "tracker_t1_update_keep_higher_clock",
            Upstream.keep_higher_clock_ebin()
          )
        )

      assert r.kind == :pass, Check.format(r)
      assert terminals(r) == [~s(["k", "peer-own"])]
    end
  end
end
