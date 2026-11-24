defmodule GlaPlus.Step11ShardReplayTest do
  @moduledoc """
  The Phoenix.Tracker findings replayed on three real, unmodified
  `Phoenix.Tracker.Shard` processes (phoenix_pubsub 8ebb24e), with every
  message delivered or lost explicitly by the test. No sleeps, no search:
  each test is one fixed sequence of deliveries.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.ShardReplay, as: R
  alias GlaPlus.Upstream

  @moduletag :upstream
  @compile {:no_warn_undefined, Phoenix.Tracker.State}

  @all [{"k", %{n: 3}}, {"peer-own", %{}}]

  setup_all do
    Upstream.ebin(:phoenix_pubsub)
    :ok
  end

  setup do
    previous = Logger.level()
    Logger.configure(level: :none)
    on_exit(fn -> Logger.configure(level: previous) end)
  end

  # Runs `fun` with Phoenix.Tracker.State taken from another build.
  defp with_state(ebin, fun) do
    load = fn dir ->
      :code.purge(Phoenix.Tracker.State)

      {:module, _} =
        :code.load_abs(String.to_charlist(Path.join(dir, "Elixir.Phoenix.Tracker.State")))
    end

    load.(ebin)

    try do
      fun.()
    after
      load.(Upstream.ebin(:phoenix_pubsub))
    end
  end

  defp presence, do: spawn(fn -> Process.sleep(:infinity) end)

  defp replace(w, pid, :retrack, :first), do: R.untrack(w, :owner, pid, "k")
  defp replace(w, pid, :retrack, :final), do: R.track(w, :owner, pid, "k", %{n: 3})
  defp replace(w, pid, :update, :first), do: R.update(w, :owner, pid, "k", %{n: 2})
  defp replace(w, pid, :update, :final), do: R.update(w, :owner, pid, "k", %{n: 3})

  # Thirty heartbeat periods of every node with nothing lost. A shard with
  # nothing new stays silent for ten periods before it sends its clock.
  defp healthy(w) do
    Enum.reduce(1..30, w, fn _, w ->
      Enum.reduce(w.nodes, w, fn node, w ->
        {w, sent} = R.heartbeat(w, node)
        R.deliver_all(w, sent)
      end)
    end)
  end

  defp final(w) do
    result = %{
      lists: Map.new(w.nodes, &{&1, R.list(&1)}),
      seen: Map.new(w.nodes, &{&1, R.seen(w, &1)}),
      rows: Map.new(w.nodes, &{&1, R.table_rows(&1)}),
      clocks: w.nodes |> Enum.map(&R.clocks/1) |> Enum.uniq(),
      log: R.log(w)
    }

    R.stop(w)
    result
  end

  # The sequence of the T1 issue draft. `first` is whose transfer_ack the
  # observer handles first; everything else is identical.
  defp lost_presence(first, variant) do
    w = R.start([:owner, :peer, :obs])
    pid = presence()

    # 1. the owner tracks "k". The peer hears it, the observer does not.
    w = R.track(w, :owner, pid, "k", %{n: 1})
    {w, sent} = R.heartbeat(w, :owner)
    {w, []} = R.deliver(w, R.find(sent, :owner, :peer, :heartbeat))
    w = R.drop(w, [R.find(sent, :owner, :obs, :heartbeat)])

    # 2. the owner replaces the tag of "k". Nobody hears that heartbeat.
    w = replace(w, pid, variant, :first)
    {w, sent} = R.heartbeat(w, :owner)
    w = R.drop(w, sent)

    # 3. the peer tracks a presence of its own, the owner gives "k" its
    #    final tag, and the observer hears both heartbeats.
    w = R.track(w, :peer, presence(), "peer-own", %{})
    w = replace(w, pid, variant, :final)
    {w, from_peer} = R.heartbeat(w, :peer)
    {w, from_owner} = R.heartbeat(w, :owner)
    {w, []} = R.deliver(w, R.find(from_owner, :owner, :obs, :heartbeat))
    {w, []} = R.deliver(w, R.find(from_peer, :peer, :obs, :heartbeat))
    w = R.drop(w, [R.find(from_owner, :owner, :peer, :heartbeat)])
    w = R.drop(w, [R.find(from_peer, :peer, :owner, :heartbeat)])

    # 4. nothing is lost from here on. The observer's next period: it asks
    #    the owner and the peer for a transfer, and both answer.
    {w, sent} = R.heartbeat(w, :obs)
    assert Enum.map(sent, &{&1.kind, &1.to}) == [transfer_req: :peer, transfer_req: :owner]
    {w, [ack_peer]} = R.deliver(w, R.find(sent, :obs, :peer, :transfer_req))
    {w, [ack_owner]} = R.deliver(w, R.find(sent, :obs, :owner, :transfer_req))
    assert {ack_peer.kind, ack_owner.kind} == {:transfer_ack, :transfer_ack}

    # THE RACE: two messages from different senders to the observer.
    acks = if first == :peer, do: [ack_peer, ack_owner], else: [ack_owner, ack_peer]

    w =
      Enum.reduce(acks, w, fn ack, w ->
        {w, []} = R.deliver(w, ack)
        w
      end)

    final(healthy(R.note(w, :acks_handled)))
  end

  for variant <- [:retrack, :update] do
    describe "lost presence (#{variant})" do
      test "peer's ack first: the observer never lists the live presence again" do
        r = lost_presence(:peer, unquote(variant))

        assert r.lists.owner == @all and r.lists.peer == @all
        assert r.lists.obs == [{"peer-own", %{}}]
        # every node has the same clock: no transfer will ever be requested
        assert [_one] = r.clocks
        # and the application on the observer was never told that "k" left
        assert r.seen.obs == @all
      end

      test "owner's ack first, everything else the same: all nodes list it" do
        r = lost_presence(:owner, unquote(variant))

        assert r.lists == %{owner: @all, peer: @all, obs: @all}
        assert r.seen == %{owner: @all, peer: @all, obs: @all}
        assert [_one] = r.clocks
      end

      test "the two runs differ only in the order of two deliveries" do
        a = lost_presence(:peer, unquote(variant))
        b = lost_presence(:owner, unquote(variant))

        # everything up to the point where both acks have been handled
        script = fn r ->
          r.log
          |> Enum.take_while(&(&1 != {:note, :acks_handled}))
          |> Enum.filter(
            &(elem(&1, 0) in [:deliver, :drop, :heartbeat, :track, :untrack, :update])
          )
        end

        assert length(script.(a)) == length(script.(b))
        differing = Enum.zip(script.(a), script.(b)) |> Enum.filter(fn {x, y} -> x != y end)

        assert differing == [
                 {{:deliver, {:transfer_ack, :peer, :obs}},
                  {:deliver, {:transfer_ack, :owner, :obs}}},
                 {{:deliver, {:transfer_ack, :owner, :obs}},
                  {:deliver, {:transfer_ack, :peer, :obs}}}
               ]
      end

      test "with both changes to State.merge/3, either order ends complete and consistent" do
        with_state(Upstream.keep_higher_and_report_ebin(), fn ->
          for first <- [:peer, :owner] do
            r = lost_presence(first, unquote(variant))
            assert r.lists == %{owner: @all, peer: @all, obs: @all}
            assert r.seen == %{owner: @all, peer: @all, obs: @all}
            assert r.rows == %{owner: {2, 2}, peer: {2, 2}, obs: {2, 2}}
          end
        end)
      end
    end
  end

  # A second, independent problem found by the model checker once the
  # property also looked at the diffs: no race is needed, one lost
  # heartbeat is enough.
  defp stale_notification(variant) do
    w = R.start([:owner, :peer, :obs])
    pid = presence()

    # the observer hears that the owner tracks "k" ...
    w = R.track(w, :owner, pid, "k", %{n: 1})
    {w, sent} = R.heartbeat(w, :owner)
    {w, []} = R.deliver(w, R.find(sent, :owner, :obs, :heartbeat))
    w = R.drop(w, [R.find(sent, :owner, :peer, :heartbeat)])

    # ... misses the heartbeat in which the owner replaces it ...
    w = replace(w, pid, variant, :first)
    {w, sent} = R.heartbeat(w, :owner)
    w = R.drop(w, sent)

    # ... and hears the next one.
    w = R.track(w, :peer, presence(), "peer-own", %{})
    w = replace(w, pid, variant, :final)
    {w, sent} = R.heartbeat(w, :owner)
    {w, []} = R.deliver(w, R.find(sent, :owner, :obs, :heartbeat))
    w = R.drop(w, [R.find(sent, :owner, :peer, :heartbeat)])

    final(healthy(w))
  end

  for variant <- [:retrack, :update] do
    describe "stale notification (#{variant})" do
      test "upstream: the observer's application keeps metadata that was replaced" do
        r = stale_notification(unquote(variant))

        # the tracker itself is right on every node ...
        assert r.lists == %{owner: @all, peer: @all, obs: @all}
        assert [_one] = r.clocks
        # ... but the observer was told of two joins of "k" and no leave,
        assert r.seen.obs == [{"k", %{n: 1}}, {"k", %{n: 3}}, {"peer-own", %{}}]
        # and its pid index holds a row too many
        assert r.rows.obs == {3, 2}
      end

      test "with both changes to State.merge/3 the diffs add up" do
        with_state(Upstream.keep_higher_and_report_ebin(), fn ->
          r = stale_notification(unquote(variant))
          assert r.lists == %{owner: @all, peer: @all, obs: @all}
          assert r.seen == %{owner: @all, peer: @all, obs: @all}
          assert r.rows.obs == {2, 2}
        end)
      end

      test "keeping the higher clock alone does not fix this one" do
        with_state(Upstream.keep_higher_clock_ebin(), fn ->
          r = stale_notification(unquote(variant))
          assert r.seen.obs == [{"k", %{n: 1}}, {"k", %{n: 3}}, {"peer-own", %{}}]
        end)
      end
    end
  end
end
