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

  describe "Tracker.update variant, losses chosen by the checker" do
    defp lossy_update(name, ebin) do
      %{
        Scenario.load("scenarios/tracker_lossy.exs")
        | name: name,
          ebin: [ebin],
          observe: true,
          clients: [
            driver:
              {Fix.TrackerLossyDriver, :run,
               [{:pid, :owner}, {:pid, :peer}, {:pid, :obs}, :update]}
          ]
      }
    end

    @tag :slow
    test "upstream diverges for good, and the losses replay on the BEAM", %{ebin: ebin} do
      r = Check.run(lossy_update("tracker_lossy_update", ebin))
      assert r.kind == :counterexample and r.property == "NoSilentDivergence"

      choices =
        for step <- r.trace,
            [_, choice] <- [Regex.run(~r/chooses :(\w+)/, step.text)],
            do: String.to_atom(choice)

      results =
        for o1 <- [:forward, :reverse], o2 <- [:forward, :reverse], o3 <- [:forward, :reverse] do
          Task.await(
            Task.async(fn ->
              Fix.TrackerLossyReplay.run(
                choices,
                [o1, o2, o3, :forward, :forward, :forward],
                :update
              )
            end)
          )
        end

      assert Enum.any?(results, &diverged_for_good?/1)

      File.write!(
        "_gla/lossy_update_outcomes.txt",
        Enum.join(GlaPlus.ModelCase.terminals(r), "\n") <> "\n" <> inspect(choices) <> "\n"
      )
    end

    @tag :slow
    test "with the 'keep the higher clock' change nothing diverges" do
      r =
        Check.run(
          lossy_update(
            "tracker_lossy_update_keep_higher_clock",
            Upstream.keep_higher_clock_ebin()
          )
        )

      assert r.kind == :pass, Check.format(r)

      assert GlaPlus.ModelCase.terminals(r) ==
               [~s({{["k", "peer-own"], ["k", "peer-own"], ["k", "peer-own"]}, true})]
    end
  end

  describe "all three replicas sample at once (their transfers race)" do
    @complete ~s({{["k", "peer-own"], ["k", "peer-own"], ["k", "peer-own"]}, true})

    defp together(name, ebin) do
      %{
        Scenario.load("scenarios/tracker_lossy.exs")
        | name: name,
          ebin: [ebin],
          observe: true,
          bounds: %{max_mailbox: 6, min_int: 0, max_int: 100_000},
          clients: [
            driver:
              {Fix.TrackerLossyDriver, :run,
               [{:pid, :owner}, {:pid, :peer}, {:pid, :obs}, :retrack, :together]}
          ]
      }
    end

    # The driver with real GenServers. Scheduling is perturbed by suspending
    # a random replica for about a millisecond, again and again; without
    # that every run takes the same, harmless, order.
    defp on_the_beam(pattern) do
      Task.await(
        Task.async(fn ->
          {:ok, o} = GenServer.start(Fix.Replica, {:owner, :gla_trk_owner, [:peer, :obs]})
          {:ok, p} = GenServer.start(Fix.Replica, {:peer, :gla_trk_peer, [:owner, :obs]})
          {:ok, b} = GenServer.start(Fix.Replica, {:obs, :gla_trk_obs, [:owner, :peer]})
          Process.put(:gla_choices, pattern)

          jitter =
            spawn(fn ->
              Stream.repeatedly(fn ->
                victim = Enum.random([o, p, b])
                :erlang.suspend_process(victim)
                Process.sleep(Enum.random(0..2))
                :erlang.resume_process(victim)
              end)
              |> Stream.run()
            end)

          {views, {c1, c2, c3}} = Fix.TrackerLossyDriver.run(o, p, b, :retrack, :together)
          Process.exit(jitter, :kill)

          for s <- [o, p, b] do
            try do
              :erlang.resume_process(s)
            catch
              _, _ -> :ok
            end

            GenServer.stop(s)
          end

          inspect({views, c1 == c2 and c2 == c3})
        end),
        60_000
      )
    end

    @tag :slow
    test "upstream: four final outcomes, and the BEAM never shows one the model does not have", %{
      ebin: ebin
    } do
      r = Check.run(together("tracker_together", ebin))
      assert r.kind == :counterexample and r.property == "NoSilentDivergence"
      model = GlaPlus.ModelCase.terminals(r)

      # a second replica can lose the presence as well
      assert model == [
               @complete,
               ~s({{["k", "peer-own"], ["peer-own"], ["k", "peer-own"]}, true}),
               ~s({{["peer-own"], ["k", "peer-own"], ["k", "peer-own"]}, true}),
               ~s({{["peer-own"], ["peer-own"], ["k", "peer-own"]}, true})
             ]

      options = [:none, :first, :second, :both]
      patterns = for a <- options, b <- options, c <- options, d <- options, do: [a, b, c, d]
      seen = for pattern <- patterns, _ <- 1..2, uniq: true, do: on_the_beam(pattern)

      # Which outcomes show up on the BEAM depends on timing, so only the
      # sound direction is asserted: everything seen is predicted.
      assert seen -- model == []
      File.write!("_gla/together_beam_outcomes.txt", Enum.join(Enum.sort(seen), "\n") <> "\n")
    end

    @tag :slow
    test "with the 'keep the higher clock' change there is one outcome" do
      r =
        Check.run(
          together("tracker_together_keep_higher_clock", Upstream.keep_higher_clock_ebin())
        )

      assert r.kind == :pass, Check.format(r)
      assert GlaPlus.ModelCase.terminals(r) == [@complete]
    end
  end
end
