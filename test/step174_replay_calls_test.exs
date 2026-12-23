defmodule GlaPlus.Step174ReplayCallsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  alias Fix.OtpCalls
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag timeout: 240_000
  @file_ "test/fixtures/otp_calls.ex"

  defp script(left, value) do
    right = if left in [:abcast, :erl_abcast], do: :receive_cast, else: :idle

    scenario =
      Scenario.new(%{
        name: "replay174_#{left}",
        files: [@file_],
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {OtpCalls, left, [{:pid, :bob}]},
          bob: {OtpCalls, right, [{:pid, :alice}]}
        ],
        keep_alive: [:alice, :bob],
        bounds: %{max_spawns: 2, max_stack: 32},
        finally: [{OtpCalls, :wrong, [value]}]
      })

    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)
    path = Path.expand(Path.join(r.dir, "replay.exs"))
    File.write!(path, Replay.script(r, scenario))
    path
  end

  for {function, expected} <- [
        collection: {2, %{local: :left, remote: :right}, :no_request},
        checked: :right,
        rpc: :right,
        rpc_exit: {:badrpc, {:EXIT, :boom}},
        rpc_multi: {[:left, :right], []},
        rpc_async: {:right, {:value, {:badrpc, {:EXIT, :boom}}}},
        rpc_cast: :right,
        erl_abcast: :abcast,
        abcast: :abcast
      ] do
    if function not in [:rpc_cast], do: @tag(:full)

    test "replay #{function} on real peers" do
      path = script(unquote(function), unquote(Macro.escape(expected)))
      reproduced(path)
    end
  end

  @tag :full
  test "a changed remote return is caught inside rpc" do
    path = script(:rpc, :right)
    dir = changed_program(path, @file_, "def report, do: node()", "def report, do: :elsewhere")
    could_not(path, ~r/spawned1 ends with|alice, ret|mailbox of alice/, dir)
  end

  @tag :full
  test "a changed broadcast is caught before it is sent" do
    path = script(:abcast, :abcast)
    dir = changed_program(path, @file_, ":sink, :hi", ":sink, :changed")
    could_not(path, ~r/alice, send/, dir)
  end

  test "a remote spawn does not issue the model's private acknowledgement on the peers" do
    assert_raise ArgumentError, ~r/Node.spawn/, fn -> script(:remote, :right) end
  end
end
