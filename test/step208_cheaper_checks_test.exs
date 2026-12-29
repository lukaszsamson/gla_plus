defmodule GlaPlus.Step208CheaperChecksTest do
  @moduledoc """
  What a check does less of since step 208 (docs/STEP41.md), and controls that
  the tests notice one that does too little.

    * `eventually:` of many states: which conditions of fairness a step meets
      is worked out once for each step (`GlaAnswered` in priv/tla/GlaLive.inc).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, TLC}
  alias GlaPlus.TLC.Output

  @moduletag :tlc
  @moduletag timeout: 240_000

  defp copy(dir, name, changes) do
    to = dir <> "_" <> name
    File.rm_rf!(to)
    File.cp_r!(dir, to)
    on_exit(fn -> File.rm_rf!(to) end)

    for {file, from, new} <- changes do
      path = Path.join(to, file)
      text = File.read!(path)
      assert [_, _] = String.split(text, from), "#{inspect(from)} is not there once in #{file}"
      File.write!(path, String.replace(text, from, new))
    end

    to
  end

  test "what a step meets is worked out for that step" do
    Application.put_env(:gla_plus, :liveness_states, 2)
    on_exit(fn -> Application.delete_env(:gla_plus, :liveness_states) end)

    r =
      Check.run(%{
        name: "cheaper_rivals",
        files: ["test/fixtures/fewer_states.ex", "test/fixtures/eventually.ex"],
        clients: [alice: {Fix.FewerStates, :rivals, []}],
        shared_ets: true,
        keep_alive: [:alice],
        eventually: [{Fix.Eventually, :done, [[:alice]]}],
        timeout: 200
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    again = &TLC.run(copy(r.dir, &1, &2), config: "live.cfg", module: "GlaLive.tla", timeout: 200)

    # control: the answer of the first step from a state is given for all of them
    {:finished, out} =
      again.("first", [
        {"GlaLive.tla", "TLCGet(6).to = gla_no' /\\ TLCGet(6).from = gla_no",
         "TLCGet(6).to # 0 /\\ gla_no' # gla_no /\\ TLCGet(6).from = gla_no"}
      ])

    assert {:property, _} = Output.parse(out).outcome
  end

  # TLC works out the last step of a trace again and looks for an equal state,
  # with the number of the step.
  test "a state that the check of many states stops at has its trace" do
    Application.put_env(:gla_plus, :liveness_states, 2)
    on_exit(fn -> Application.delete_env(:gla_plus, :liveness_states) end)

    r =
      Check.run(%{
        name: "cheaper_stop",
        files: ["test/fixtures/eventually.ex"],
        servers: [server: {Fix.Eventually.Server, :answers}],
        bounds: %{max_mailbox: 1},
        clients: [
          alice: {Fix.Eventually, :ask, [{:pid, :server}]},
          bob: {Fix.Eventually, :ask, [{:pid, :server}]}
        ],
        eventually: [{Fix.Eventually, :done, [[:alice]]}],
        timeout: 200
      })

    text = Check.format(r)
    assert r.kind == :inconclusive and r.reason =~ "mailbox", text
    assert text =~ ~r/2 \[bob *\] calls server/
    refute text =~ "gla_no"

    # control: numbers that go on over the whole run
    to =
      copy(r.dir, "on", [
        {"GlaLive.tla", " /\\ TLCSet(7, gla_no)", ""},
        {"GlaLive.tla", "TLCSet(6, GlaNoAnswer) /\\ gla_no = 0",
         "TLCSet(6, GlaNoAnswer) /\\ TLCSet(7, 0) /\\ gla_no = 0"}
      ])

    {:finished, out} = TLC.run(to, config: "live.cfg", module: "GlaLive.tla", timeout: 200)
    assert out =~ "Failed to recover"
  end
end
