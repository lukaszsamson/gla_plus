defmodule GlaPlus.Step7TrackerStateTest do
  @moduledoc """
  Unmodified `Phoenix.Tracker.State`, `Clock` and `DeltaGeneration` from
  phoenix_pubsub, driven by `Fix.Tracker` the way the shard drives them.
  Sequential scripts: the model must compute what the BEAM computes.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, Fix.TrackerScript}

  @modules [Phoenix.Tracker.State, Phoenix.Tracker.Clock, Phoenix.Tracker.DeltaGeneration]

  setup_all do
    ebin = Upstream.ebin(:phoenix_pubsub)
    Logger.configure(level: :none)
    Loader.compile_file("test/fixtures/tracker.ex")
    {:ok, ebin: ebin}
  end

  defp beam(fun, args), do: Task.await(Task.async(fn -> apply(Fix.TrackerScript, fun, args) end))

  defp model(name, fun, args, ebin) do
    r =
      Check.run(%{
        name: name,
        ebin: [ebin],
        files: ["test/fixtures/tracker.ex"],
        modules: @modules,
        clients: [c1: {Fix.TrackerScript, fun, args}],
        bounds: %{max_mailbox: 1, min_int: 0, max_int: 100_000},
        props: "scenarios/results_props.tla",
        allow_crash: true,
        observe: true
      })

    assert r.kind == :pass, Check.format(r)
    [obs] = r.terminals
    assert ["ok", v] = Value.get(obs, {:mv, "c1"})
    Value.to_elixir(v)
  end

  test "join, heartbeat, merge, leave", %{ebin: ebin} do
    assert model("trk_basics", :basics, [], ebin) == beam(:basics, [])
  end

  test "transfer request and ack", %{ebin: ebin} do
    assert model("trk_transfer", :transfer, [], ebin) == beam(:transfer, [])
  end

  test "the finding's sequence, owner's ack first: everything is listed", %{ebin: ebin} do
    result = model("trk_t1_owner_first", :t1, [:owner_first], ebin)
    assert result == beam(:t1, [:owner_first])
    assert {[:peer, :owner], ["k", "peer-own"], ["k"], _, _} = result
  end

  test "the finding's sequence, peer's ack first: the observer loses a live presence", %{
    ebin: ebin
  } do
    result = model("trk_t1_peer_first", :t1, [:peer_first], ebin)
    assert result == beam(:t1, [:peer_first])
    {asked, observer_view, owner_view, observer_clock, owner_clock} = result
    assert asked == [:peer, :owner]
    assert owner_view == ["k"]
    refute "k" in observer_view
    # and nothing will repair it: the observer already has the owner's clock
    assert observer_clock[{:owner, 1}] == owner_clock[{:owner, 1}]
  end

  describe "Tracker.update variant (State.leave_join/5)" do
    test "owner's ack first: everything is listed", %{ebin: ebin} do
      result = model("trk_t1_update_owner_first", :t1, [:owner_first, :update], ebin)
      assert result == beam(:t1, [:owner_first, :update])
      assert {[:peer, :owner], ["k", "peer-own"], ["k"], _, _} = result
    end

    test "peer's ack first: the observer loses the presence", %{ebin: ebin} do
      result = model("trk_t1_update_peer_first", :t1, [:peer_first, :update], ebin)
      assert result == beam(:t1, [:peer_first, :update])
      assert {[:peer, :owner], ["peer-own"], ["k"], observer_clock, owner_clock} = result
      assert observer_clock[{:owner, 1}] == owner_clock[{:owner, 1}]
    end
  end
end
