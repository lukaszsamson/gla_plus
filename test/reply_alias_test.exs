defmodule GlaPlus.ReplyAliasTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias Fix.ReplyAlias, as: Fix
  @moduletag :tlc
  @moduletag :full
  @file_ "test/fixtures/reply_alias.ex"
  @compile {:no_warn_undefined, [Fix]}

  setup_all do
    Loader.compile_file(@file_)
    :ok
  end

  defp model(mode, signals) do
    Check.run(%{
      name: "reply_alias_#{mode}_#{signals}",
      files: [@file_],
      servers: [srva: {Fix, :caller}, srvb: {Fix, mode}],
      clients: [alice: {Fix, :run, [{:pid, :srva}, {:pid, :srvb}]}],
      async_signals: signals,
      checks: [:one_outcome],
      bounds: %{max_int: 5000, max_call_timeouts: 0}
    })
  end

  defp beam(mode) do
    {:ok, a} = GenServer.start(Fix, :caller)
    {:ok, b} = GenServer.start(Fix, mode)
    task = Task.async(Fix, :run, [a, b])

    try do
      if mode == :bare_only do
        # The model asks about the cycle before any timeout. Inspect both
        # pending messages, then supply the missing answer on the BEAM.
        ref = pending(a, b, 500)
        assert Task.yield(task, 0) == nil
        GenServer.reply({a, [:alias | ref]}, :right)
      end

      assert Task.await(task) == :right
    after
      Task.shutdown(task, :brutal_kill)
      Process.exit(a, :kill)
      Process.exit(b, :kill)
    end
  end

  defp pending(a, b, n) do
    case Process.info(a, :messages) do
      {:messages, [{ref, :wrong}, {:"$gen_call", {^b, _}, :back}]} when is_reference(ref) ->
        ref

      _ ->
        assert n > 0, "missing the unmatched reply or the call back"
        Process.sleep(5)
        pending(a, b, n - 1)
    end
  end

  for mode <- [:bare, :alias] do
    test "only the complete alias tag answers a finite call (#{mode})" do
      beam(unquote(mode))
      r = model(unquote(mode), false)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [%{alice: {:ok, :right}}] = r.terminals
    end
  end

  test "a reply with the bare reference cannot break a wait cycle" do
    beam(:bare_only)

    for signals <- [false, :all] do
      r = model(:bare_only, signals)
      assert {r.kind, r.property} == {:counterexample, "NoWaitCycle"}, Check.format(r)
    end
  end
end
