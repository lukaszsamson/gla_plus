defmodule GlaPlus.Step10TrackerLossyTest do
  @moduledoc """
  Phoenix.Tracker with the heartbeat losses chosen by the model checker:
  four heartbeats, each reaching a chosen subset of the other replicas
  (256 patterns), then two healthy rounds. Unmodified phoenix_pubsub 8ebb24e.

  Property: once all clocks are equal (so no transfer will be requested
  again), every replica lists everything that is tracked.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Scenario, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 3_600_000
  @compile {:no_warn_undefined, Fix.TrackerLossyReplay}

  @truth ["k", "peer-own"]

  setup_all do
    ebin = Upstream.ebin(:phoenix_pubsub)
    Logger.configure(level: :none)
    Loader.compile_file("test/fixtures/tracker.ex")
    {:ok, ebin: ebin}
  end

  defp replay(choices, orders),
    do: Task.await(Task.async(fn -> Fix.TrackerLossyReplay.run(choices, orders) end))

  defp diverged_for_good?(result) do
    {a, b, c} = result.clocks
    a == b and b == c and Tuple.to_list(result.views) != [@truth, @truth, @truth]
  end

  @tag :slow
  test "upstream: the checker finds a loss pattern and an ack order that diverge for good, and it replays on the BEAM" do
    r = Check.run(Scenario.load("scenarios/tracker_lossy.exs"))
    assert r.kind == :counterexample and r.property == "NoSilentDivergence"

    # the four heartbeat choices the checker made
    choices =
      for step <- r.trace,
          [_, choice] <- [Regex.run(~r/chooses :(\w+)/, step.text)],
          do: String.to_atom(choice)

    assert length(choices) == 4

    # Replay those losses against the real code. The checker also picked
    # ack orders; rather than decode them, try every combination and
    # require that at least one diverges for good while another converges.
    results =
      for o1 <- [:forward, :reverse], o2 <- [:forward, :reverse], o3 <- [:forward, :reverse] do
        replay(choices, [o1, o2, o3, :forward, :forward, :forward])
      end

    assert Enum.any?(results, &diverged_for_good?/1)
    assert Enum.any?(results, &(Tuple.to_list(&1.views) == [@truth, @truth, @truth]))
  end

  @tag :slow
  test "with the 'keep the higher clock' change, no loss pattern and no ack order diverges" do
    scenario = %{
      Scenario.load("scenarios/tracker_lossy.exs")
      | name: "tracker_lossy_keep_higher_clock",
        ebin: [Upstream.keep_higher_clock_ebin()],
        observe: true
    }

    r = Check.run(scenario)
    assert r.kind == :pass, Check.format(r)

    assert GlaPlus.ModelCase.terminals(r) ==
             [~s({{["k", "peer-own"], ["k", "peer-own"], ["k", "peer-own"]}, true})]
  end

  test "the schedule found on 2026-11-24 replays on the BEAM" do
    lost = replay([:first, :none, :none, :second], List.duplicate(:forward, 6))
    assert lost.views == {["peer-own"], @truth, @truth}
    assert diverged_for_good?(lost)

    fine = replay([:first, :none, :none, :second], [:reverse | List.duplicate(:forward, 5)])
    assert fine.views == {@truth, @truth, @truth}
  end
end
