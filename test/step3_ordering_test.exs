defmodule GlaPlus.Step3OrderingTest do
  @moduledoc """
  Step 3: message ordering. Messages from one sender to one receiver keep
  their order; messages from different senders do not. And a server that
  waits for a nested reply must not handle anything else meanwhile.
  """
  use ExUnit.Case, async: false
  import GlaPlus.ModelCase
  alias GlaPlus.{Check, Scenario}

  @moduletag :tlc
  @moduletag timeout: 600_000

  defp relay(extra),
    do: Map.merge(Map.from_struct(Scenario.load("scenarios/relay_race.exs")), extra)

  test "relayed cast vs own call: the call can overtake, and the client reads the old value" do
    r = Check.run(relay(%{}))
    assert r.kind == :counterexample and r.property == "ReadsWhatItSet"
    assert terminals(r) == ["(c1 :> :set)", "(c1 :> :unset)"]

    # the worker answers :get before the relay has forwarded anything
    refute Enum.any?(r.trace, &(&1.text =~ "handle_cast(:set)"))
    assert Check.format(r) =~ "handle_call(:get) from c1, returns {:reply, :unset, :unset}"
  end

  @tag :full
  test "cast then call from the same process always arrive in order" do
    r =
      Check.run(
        relay(%{
          name: "relay_direct",
          clients: [c1: {Fix.RelayClient, :set_directly_then_get, [{:pid, :worker}]}]
        })
      )

    assert r.kind == :pass
    assert terminals(r) == ["(c1 :> :set)"]
  end

  @tag :full
  test "repaired with a synchronous chain: always reads :set" do
    r =
      Check.run(
        relay(%{
          name: "relay_sync",
          clients: [
            c1: {Fix.RelayClient, :set_via_relay_sync_then_get, [{:pid, :relay}, {:pid, :worker}]}
          ]
        })
      )

    assert r.kind == :pass
    assert terminals(r) == ["(c1 :> :set)"]
  end

  @tag :full
  test "two racing clients: the repaired one is never affected by the buggy one's schedule" do
    r =
      Check.run(
        relay(%{
          name: "relay_two",
          invariants: [],
          clients: [
            c1:
              {Fix.RelayClient, :set_via_relay_sync_then_get, [{:pid, :relay}, {:pid, :worker}]},
            c2: {Fix.RelayClient, :set_via_relay_then_get, [{:pid, :relay}, {:pid, :worker}]}
          ],
          bounds: %{max_mailbox: 3, min_int: 0, max_int: 1}
        })
      )

    assert r.kind == :pass
    assert terminals(r) == ["(c1 :> :set @@ c2 :> :set)", "(c1 :> :set @@ c2 :> :unset)"]
  end

  describe "a cast arriving while the server waits for a nested reply" do
    defp busy(extra),
      do: Map.merge(Map.from_struct(Scenario.load("scenarios/busy_cast.exs")), extra)

    @tag :full
    test "that interleaving is reachable (the probe invariant is violated)" do
      r = Check.run(busy(%{name: "busy_probe", invariants: ["CastNeverWaitsBehindACall"]}))
      assert r.kind == :counterexample and r.property == "CastNeverWaitsBehindACall"
      assert List.last(r.trace).text =~ "casts :note to busy"
    end

    @tag :full
    test "the server takes the reply first, then the cast; nothing is lost or stuck" do
      r = Check.run(busy(%{}))
      assert r.kind == :pass
      # log is newest first: the cast is handled before or after the call, never during
      assert terminals(r) == ["[:noted, :worked]", "[:worked, :noted]"]
    end
  end
end
