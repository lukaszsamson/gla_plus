defmodule GlaPlus.Step10TrackerLossyTest do
  @moduledoc """
  Phoenix.Tracker with the heartbeat losses chosen by the model checker:
  four heartbeats, each reaching a chosen subset of the other replicas
  (256 patterns), then two healthy rounds. phoenix_pubsub 79d97f0,
  unmodified or with a candidate change to `State.merge/3`.

  Properties (scenarios/tracker_lossy_props.tla):

    * NoSilentDivergence: once all clocks are equal (so no transfer will be
      requested again), every replica lists everything that is tracked;
    * NotificationsMatchState: the joins and leaves handed to the
      application add up to what the replica lists;
    * PidIndexMatchesValues: the pid index has one row per value.

  A terminal observation is {views, clocks equal?, diffs add up?, pid
  index adds up?}.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Scenario, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 3_600_000
  @compile {:no_warn_undefined, [Fix.TrackerLossyReplay, Fix.TrackerLossyDriver, Fix.Replica]}

  @truth ["k", "peer-own"]
  @all_props ["NoSilentDivergence", "NotificationsMatchState", "PidIndexMatchesValues"]

  @complete ~s({{["k", "peer-own"], ["k", "peer-own"], ["k", "peer-own"]}, true, true, true})
  @stale ~s({{["k", "peer-own"], ["k", "peer-own"], ["k", "peer-own"]}, true, false, false})
  @obs_lost ~s({{["peer-own"], ["k", "peer-own"], ["k", "peer-own"]}, true, false, true})
  @obs_lost_stale ~s({{["peer-own"], ["k", "peer-own"], ["k", "peer-own"]}, true, false, false})
  @both_lost ~s({{["peer-own"], ["peer-own"], ["k", "peer-own"]}, true, false, true})

  setup_all do
    ebin = Upstream.ebin(:phoenix_pubsub)
    Logger.configure(level: :none)
    Loader.compile_file("test/fixtures/tracker.ex")
    {:ok, ebin: ebin}
  end

  defp scenario(name, ebin, opts \\ []) do
    variant = Keyword.get(opts, :variant, :retrack)
    sampling = Keyword.get(opts, :sampling, :in_turn)

    %{
      Scenario.load("scenarios/tracker_lossy.exs")
      | name: name,
        ebin: [ebin],
        observe: true,
        invariants: Keyword.get(opts, :invariants, @all_props),
        bounds: %{max_mailbox: 6, min_int: 0, max_int: 100_000},
        clients: [
          driver:
            {Fix.TrackerLossyDriver, :run,
             [{:pid, :owner}, {:pid, :peer}, {:pid, :obs}, variant, sampling]}
        ]
    }
  end

  defp terminals(r), do: GlaPlus.ModelCase.terminals(r)

  defp replay(choices, orders, variant \\ :retrack),
    do: Task.await(Task.async(fn -> Fix.TrackerLossyReplay.run(choices, orders, variant) end))

  defp diverged_for_good?(result) do
    {a, b, c} = result.clocks
    a == b and b == c and Tuple.to_list(result.views) != [@truth, @truth, @truth]
  end

  defp choices(r) do
    for step <- r.trace,
        [_, choice] <- [Regex.run(~r/chooses :(\w+)/, step.text)],
        do: String.to_atom(choice)
  end

  defp ack_orders do
    for o1 <- [:forward, :reverse],
        o2 <- [:forward, :reverse],
        o3 <- [:forward, :reverse],
        do: [o1, o2, o3, :forward, :forward, :forward]
  end

  # ---------------------------------------------------------------------
  # Schedules the checker found earlier, replayed on the BEAM (fast).

  test "lost presence: the schedule found on 2026-11-24 replays on the BEAM" do
    lost = replay([:first, :none, :none, :second], List.duplicate(:forward, 6))
    assert lost.views == {["peer-own"], @truth, @truth}
    assert diverged_for_good?(lost)

    # the observer's application still believes "k" is there
    {{seen, listed, _, _}, _, _} = lost.audit
    assert seen == [{"k", %{n: 3}}, {"peer-own", %{}}]
    assert listed == [{"peer-own", %{}}]

    fine = replay([:first, :none, :none, :second], [:reverse | List.duplicate(:forward, 5)])
    assert fine.views == {@truth, @truth, @truth}
  end

  test "stale notification: found once the property looked at the diffs; any ack order" do
    for orders <- ack_orders() do
      r = replay([:second, :none, :first, :second], orders)
      assert r.views == {@truth, @truth, @truth}
      {{seen, listed, pid_rows, value_rows}, _, _} = r.audit
      assert listed == [{"k", %{n: 3}}, {"peer-own", %{}}]
      # a join of the new metadata with no leave of the old, and a second
      # row in the pid index
      assert seen == [{"k", %{n: 1}}, {"k", %{n: 3}}, {"peer-own", %{}}]
      assert {pid_rows, value_rows} == {3, 2}
    end
  end

  # ---------------------------------------------------------------------
  # Explorations.

  @tag :slow
  test "upstream: a loss pattern and an ack order that lose a presence for good; replays on the BEAM",
       %{ebin: ebin} do
    r = Check.run(scenario("tracker_lossy", ebin, invariants: ["NoSilentDivergence"]))
    assert r.kind == :counterexample and r.property == "NoSilentDivergence"

    found = choices(r)
    assert length(found) == 4

    # Replay those losses against the real code. The checker also picked
    # ack orders; rather than decode them, try every combination and
    # require that at least one diverges for good while another converges.
    results = for orders <- ack_orders(), do: replay(found, orders)
    assert Enum.any?(results, &diverged_for_good?/1)
    assert Enum.any?(results, &(Tuple.to_list(&1.views) == [@truth, @truth, @truth]))
  end

  @tag :slow
  test "upstream: all final outcomes", %{ebin: ebin} do
    r = Check.run(scenario("tracker_lossy_all", ebin))
    assert r.kind == :counterexample and r.property in @all_props
    assert terminals(r) == Enum.sort([@complete, @stale, @obs_lost, @obs_lost_stale])
  end

  @tag :slow
  test "upstream, Tracker.update variant: the same outcomes; the losses replay on the BEAM",
       %{ebin: ebin} do
    r = Check.run(scenario("tracker_lossy_update", ebin, variant: :update))
    assert r.kind == :counterexample
    assert terminals(r) == Enum.sort([@complete, @stale, @obs_lost, @obs_lost_stale])

    r =
      Check.run(
        scenario("tracker_lossy_update_div", ebin,
          variant: :update,
          invariants: ["NoSilentDivergence"]
        )
      )

    assert r.kind == :counterexample
    results = for orders <- ack_orders(), do: replay(choices(r), orders, :update)
    assert Enum.any?(results, &diverged_for_good?/1)
  end

  describe "candidate changes to State.merge/3" do
    @tag :slow
    test "keep the higher clock AND report an overwrite as a leave: one outcome, all properties" do
      ebin = Upstream.keep_higher_and_report_ebin()

      for {name, opts} <- [
            {"tracker_fix", []},
            {"tracker_fix_update", [variant: :update]}
          ] do
        r = Check.run(scenario(name, ebin, opts))
        assert r.kind == :pass, Check.format(r)
        assert terminals(r) == [@complete]
      end
    end

    @tag :slow
    test "keeping the higher clock alone keeps every presence but not the notifications" do
      r = Check.run(scenario("tracker_keep_only", Upstream.keep_higher_clock_ebin()))
      assert r.kind == :counterexample
      assert r.property in ["NotificationsMatchState", "PidIndexMatchesValues"]
      assert terminals(r) == Enum.sort([@complete, @stale])
    end

    @tag :slow
    test "treating an overwrite as a leave and forgetting the old tag also passes" do
      r = Check.run(scenario("tracker_replace_as_leave", Upstream.replace_as_leave_ebin()))
      assert r.kind == :pass, Check.format(r)
      assert terminals(r) == [@complete]
    end

    # The properties must be able to tell a wrong fix from a right one.
    @tag :slow
    test "two incomplete changes are caught: every presence is listed, the diffs are wrong" do
      for {name, ebin} <- [
            {"tracker_filter_insert_only", Upstream.filter_insert_only_ebin()},
            {"tracker_relearn_only", Upstream.relearn_overwritten_ebin()}
          ] do
        r = Check.run(scenario(name, ebin))
        assert r.kind == :counterexample, Check.format(r)
        assert r.property in ["NotificationsMatchState", "PidIndexMatchesValues"]
        assert @stale in terminals(r)
        refute Enum.any?(terminals(r), &(&1 =~ ~s({["peer-own"],)))
      end
    end
  end

  describe "all three replicas sample at once (their transfers race)" do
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

          {views, {c1, c2, c3}, audit} =
            Fix.TrackerLossyDriver.run(o, p, b, :retrack, :together)

          Process.exit(jitter, :kill)

          for s <- [o, p, b] do
            try do
              :erlang.resume_process(s)
            catch
              _, _ -> :ok
            end

            GenServer.stop(s)
          end

          audits = Tuple.to_list(audit)

          inspect(
            {views, c1 == c2 and c2 == c3,
             Enum.all?(audits, fn {seen, listed, _, _} -> seen == listed end),
             Enum.all?(audits, fn {_, _, pid_rows, value_rows} -> pid_rows == value_rows end)}
          )
        end),
        60_000
      )
    end

    @tag :slow
    test "upstream: five final outcomes, and the BEAM never shows one the model does not have",
         %{ebin: ebin} do
      r = Check.run(scenario("tracker_together", ebin, sampling: :together))
      assert r.kind == :counterexample
      model = terminals(r)

      # a second replica can lose the presence as well
      assert model == Enum.sort([@complete, @stale, @obs_lost, @obs_lost_stale, @both_lost])

      options = [:none, :first, :second, :both]
      patterns = for a <- options, b <- options, c <- options, d <- options, do: [a, b, c, d]
      seen = for pattern <- patterns, _ <- 1..2, uniq: true, do: on_the_beam(pattern)

      # Which outcomes show up on the BEAM depends on timing, so only the
      # sound direction is asserted: everything seen is predicted.
      assert seen -- model == []
      File.write!("_gla/together_beam_outcomes.txt", Enum.join(Enum.sort(seen), "\n") <> "\n")
    end

    @tag :slow
    test "with both changes there is one outcome" do
      r =
        Check.run(
          scenario("tracker_together_fix", Upstream.keep_higher_and_report_ebin(),
            sampling: :together
          )
        )

      assert r.kind == :pass, Check.format(r)
      assert terminals(r) == [@complete]
    end
  end
end
