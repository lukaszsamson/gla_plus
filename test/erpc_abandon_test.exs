defmodule GlaPlus.ErpcAbandonTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelCase, RealRuns, TwoNodes}

  @moduletag :tlc
  @moduletag :tmp_dir
  @moduletag timeout: 180_000
  @file_ "test/fixtures/erpc_abandon.ex"

  setup %{tmp_dir: dir} do
    :ok = TwoNodes.compile(dir, [])
    :ok = ModelCase.write_fixture(dir, @file_)
  end

  defp scenario(fun) do
    %{
      name: "erpc_abandon_#{fun}",
      files: [@file_],
      nodes: [left: [:alice], right: [:bob]],
      clients: [
        alice: {Fix.ErpcAbandon, fun, [{:pid, :bob}]},
        bob: {Fix.ErpcAbandon, :idle, [{:pid, :alice}]}
      ],
      keep_alive: [:alice, :bob],
      checks: [:one_outcome, :no_stray_messages, :no_leftover_monitors],
      bounds: %{max_spawns: 1},
      clock: :quiet
    }
  end

  test "a reply after abandonment still exits with the request tag", %{tmp_dir: dir} do
    assert RealRuns.two(dir, Fix.ErpcAbandon, :run, :idle) ==
             {{:ok, {:abandoned, :returned}}, {:ok, :ok}}

    r = Check.run(scenario(:run))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert [%{alice: {:ok, {:abandoned, :returned}}}] = r.terminals
  end

  @tag :full
  test "killing an abandoned worker is still a crash", %{tmp_dir: dir} do
    assert RealRuns.two(dir, Fix.ErpcAbandon, :killed, :idle) ==
             {{:ok, {:abandoned, :killed}}, {:ok, :ok}}

    r = Check.run(scenario(:killed))
    assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
  end
end
