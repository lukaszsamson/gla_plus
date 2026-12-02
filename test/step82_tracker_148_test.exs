defmodule GlaPlus.Step82Tracker148Test do
  @moduledoc """
  phoenix_pubsub #148 (a stale transfer from a third replica overwrites a
  newer value) and #214 (the same presence added on two replicas), as
  scripts around the unmodified `Phoenix.Tracker.State`: the model
  computes what the BEAM computes, step for step.

  #148 is the mechanism the Tracker scenarios of steps 7 to 14 find by
  exploration (owner, peer, observer; the peer's ack first). What those
  scenarios do not have, and these scripts do:

    * the value after the stale transfer and before the owner's: the old
      metadata is listed;
    * a leave of that pid afterwards: `remove/4` finds two rows in the pid
      index and the shard would crash with `{:badmatch, 2}`;
    * the same `{topic, pid, key}` added on two replicas: two others that
      merge the adds in different orders keep different values.

  With "keep the higher clock" (what PR #213 does for one replica's tags)
  the first two are gone.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Upstream}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, Fix.I148}
  @file_ "test/fixtures/tracker_148.ex"
  @modules [Phoenix.Tracker.State, Phoenix.Tracker.Clock, Phoenix.Tracker.DeltaGeneration]

  setup_all do
    ebin = Upstream.ebin(:phoenix_pubsub)
    Logger.configure(level: :none)
    Loader.compile_file(@file_)
    {:ok, ebin: ebin}
  end

  defp beam(fun, args), do: Task.await(Task.async(fn -> apply(Fix.I148, fun, args) end))

  defp model(name, fun, args, ebin) do
    r =
      Check.run(%{
        name: name,
        ebin: [ebin],
        files: [@file_],
        modules: @modules,
        clients: [c1: {Fix.I148, fun, args}],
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

  test "#148: the stale value is listed, then the presence is gone", %{ebin: ebin} do
    result = model("trk148_stale", :stale, [false], ebin)
    assert result == beam(:stale, [false])

    assert result ==
             {{[%{v: "second"}], 1, 1}, {[%{v: "initial"}], 2, 1}, {[], 0, 0}}
  end

  test "#148: a leave after the stale transfer finds two rows in the pid index", %{ebin: ebin} do
    result = model("trk148_leave", :stale, [true], ebin)
    assert result == beam(:stale, [true])
    assert {_, {[%{v: "initial"}], 2, 1}, {:badmatch, 2}} = result
  end

  test "#214: two replicas that merge the same adds in different orders disagree", %{ebin: ebin} do
    result = model("trk214_add_add", :add_add, [], ebin)
    assert result == beam(:add_add, [])
    assert {{[%{from: :b}], 2, 1}, {[%{from: :a}], 2, 1}} = result
  end

  test "#148 with 'keep the higher clock': the newer value stays and the leave is clean" do
    ebin = Upstream.keep_higher_clock_ebin()
    fresh = {[%{v: "second"}], 1, 1}
    assert model("trk148_stale_kept", :stale, [false], ebin) == {fresh, fresh, fresh}
    assert model("trk148_leave_kept", :stale, [true], ebin) == {fresh, fresh, :left}
  end
end
