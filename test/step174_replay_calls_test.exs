defmodule GlaPlus.Step174ReplayCallsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Scenario
  alias Fix.OtpCalls
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag timeout: timeout(240_000)
  @file_ "test/fixtures/otp_calls.ex"

  setup_all :start_searches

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

    replay_script(__MODULE__, scenario)
  end

  @elsewhere {"def report, do: node()", "def report, do: :elsewhere"}
  @bang {"def fail, do: exit(:boom)", "def fail, do: exit(:bang)"}
  @cast {":sink, :hi", ":sink, :changed"}

  # what is called, what it returns, and a changed program of which the
  # counterexample must not be reproduced, with what the script says then
  @calls [
    {:collection, {2, %{local: :left, remote: :right}, :no_request}, @elsewhere,
     "spawned1 ends with"},
    {:checked, :right, {"fn -> node() end", "fn -> :elsewhere end"}, "spawned1 ends with"},
    {:rpc, :right, @elsewhere, "spawned1 ends with"},
    {:rpc_exit, {:badrpc, {:EXIT, :boom}}, @bang, "spawned1 ends with"},
    {:rpc_multi, {[:left, :right], []}, @elsewhere, "spawned1 ends with"},
    {:rpc_async, {:right, {:value, {:badrpc, {:EXIT, :boom}}}}, @bang, "spawned2 ends with"},
    {:rpc_cast, :right, {"{:here, self(), node()}", "{:here, self(), :elsewhere}"},
     "spawned1, send"},
    {:erl_abcast, :abcast, @cast, "alice, send"},
    {:abcast, :abcast, @cast, "alice, send"}
  ]

  for {function, expected, {text, by}, says} <- @calls do
    if function != :rpc, do: @tag(:full)

    test "replay #{function} on real peers, and not with a changed program" do
      path = script(unquote(function), unquote(Macro.escape(expected)))
      reproduced(path)

      dir = changed_program(path, @file_, unquote(text), unquote(by))
      could_not(path, ~r/step \d+: #{unquote(says)}/, dir)
    end

    @tag :full
    test "replay #{function}: a tampered trace" do
      path = script(unquote(function), unquote(Macro.escape(expected)))
      arrives = ~r/receives a \w+ signal|reaches :right|arrives, and receives it/

      # an arrival is missing: the first, the last
      last = path |> File.read!() |> then(&Regex.scan(~r/^  # \d+ \[.*$/m, &1)) |> List.flatten()
      count = Enum.count(last, &(&1 =~ arrives))

      # it comes after the step that needs it
      i = Enum.find_index(last, &(&1 =~ arrives))
      [_, a] = Regex.run(~r/# (\d+)/, Enum.at(last, i))
      [_, b] = Regex.run(~r/# (\d+)/, Enum.at(last, i + 1))

      controls([
        fn ->
          could_not(
            drop(path, "last.exs", {arrives, count}),
            ~r/step \d+: .*The delivery at step \d+ has not run/
          )
        end,
        fn -> could_not(drop(path, "first.exs", arrives), ~r/step \d+: /) end,
        fn ->
          could_not(
            swap(path, "late.exs", String.to_integer(a), String.to_integer(b)),
            ~r/step \d+: /
          )
        end,
        fn -> not_reproduced(change(path, "end.exs", "bob: {:ok, ", "bob: {:no, ")) end
      ])
    end
  end

  @tag :full
  test "a remote spawn does not issue the model's private acknowledgement on the peers" do
    assert_raise ArgumentError, ~r/Node.spawn/, fn -> script(:remote, :right) end
  end
end
