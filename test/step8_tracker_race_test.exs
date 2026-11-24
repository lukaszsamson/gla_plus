defmodule GlaPlus.Step8TrackerRaceTest do
  @moduledoc """
  The Phoenix.Tracker finding (T1) as a concurrent scenario: three replica
  processes around the unmodified `Phoenix.Tracker.State` of phoenix_pubsub
  8ebb24e. The scenario scripts the heartbeat loss; the order in which the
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

  # First fix direction from the issue draft: when a join would replace an
  # entry with the same {topic, pid, key} from the same replica, keep the
  # one with the higher clock.
  @fix """
      true = :ets.insert(local.values, newer_only(local.values, joins))
  """
  @helper """

    defp newer_only(values, joins) do
      Enum.reject(joins, fn {value_key, _meta, {replica, clock}} ->
        case :ets.lookup(values, value_key) do
          [{_key, _meta, {^replica, existing}}] -> existing > clock
          _other -> false
        end
      end)
    end

    defp replica_users(
  """

  test "with the 'keep the higher clock' change to merge/3, this scenario converges" do
    ebin =
      Upstream.patched_ebin(:phoenix_pubsub, "keep-higher-clock", fn dir ->
        path = Path.join(dir, "lib/phoenix/tracker/state.ex")
        source = File.read!(path)
        assert source =~ "    true = :ets.insert(local.values, joins)\n"
        assert source =~ "\n  defp replica_users("

        patched =
          source
          |> String.replace("    true = :ets.insert(local.values, joins)\n", @fix, global: false)
          |> String.replace("\n  defp replica_users(", String.trim_trailing(@helper),
            global: false
          )

        File.write!(path, patched)
      end)

    scenario = %{
      Scenario.load("scenarios/tracker_t1.exs")
      | name: "tracker_t1_keep_higher_clock",
        ebin: [ebin]
    }

    r = Check.run(scenario)

    assert r.kind == :pass, Check.format(r)
    assert terminals(r) == [~s(["k", "peer-own"])]
  end
end
