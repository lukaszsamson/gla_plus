defmodule GlaPlus.Step208CheaperChecksTest do
  @moduledoc """
  What a check does less of since step 208 (docs/STEP41.md), and controls that
  the tests notice one that does too little.

    * an exchange of names that all have applied: two states that differ only
      in which list has an end of the exchange are one for the VIEW
      (`GnExSeen`). The states with and without that are the same, up to that
      difference;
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

  # Every state of the model as the VIEW has it, with whether the run has ended
  # there, and how many states TLC kept.
  defp states(dir, name, view) do
    to =
      copy(dir, name, [
        {"GlaKernel.tla", "THEN 0 ELSE GlaSysSeen,", "THEN 0 ELSE #{view},"},
        {"MC.tla", "\nGlaMinInt == ",
         "\nGlaSeen == PrintT(\"GLA_SEEN\" \\o ToString(<<Ended, status, st, frame, mbox, result, refc, heap, halt, pgNet, GlaSysSeen>>))\nGlaMinInt == "}
      ])

    [head, _] = to |> Path.join("MC.cfg") |> File.read!() |> String.split("INVARIANTS\n")
    File.write!(Path.join(to, "MC.cfg"), head <> "INVARIANTS\n  GlaSeen\n")
    {:finished, out} = TLC.run(to, timeout: 200)
    assert out =~ "No error has been found", String.slice(out, -2000, 2000)
    lines = for "\"GLA_SEEN" <> state <- String.split(out, "\n"), do: state
    {length(lines), MapSet.new(lines)}
  end

  # (three nodes, each state printed three times)
  @tag :full
  test "an exchange that all have applied: the same states, without those that differ in nothing" do
    r =
      Check.run(%{
        name: "cheaper_cut",
        files: ["test/fixtures/global_races.ex", "test/fixtures/counter.ex"],
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        servers: [bob: {Fix.Counter, 0}, carol: {Fix.Counter, 0}],
        clients: [alice: {Fix.GlobalRaces, :tells_third, [{:pid, :bob}, {:pid, :carol}]}],
        connect_all: true,
        checks: []
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    {fewer, now} = states(r.dir, "now", "GlaSysSeen")
    {more, before} = states(r.dir, "before", "sys")
    assert MapSet.equal?(now, before)
    assert fewer < more

    # control: a VIEW without the lists loses states that a run can be in
    {_, wrong} =
      states(
        r.dir,
        "wrong",
        "(IF sys.gnEx.phase = \"unlock\" THEN [sys EXCEPT !.gnEx.ga = {}, !.gnEx.gb = {}] ELSE sys)"
      )

    assert MapSet.size(MapSet.difference(before, wrong)) > 0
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

    # of each step and condition the same as when each is asked of the note
    old = """
    GlaMetOld(i) ==
      GlaKnown /\\ \\E g \\in {TLCGet(5)} :
        \\/ i \\notin g.away \\/ i \\in g.loops
        \\/ \\E n \\in 1..Len(g.to) : i \\in g.to[n][1] /\\ g.to[n][2] = GlaKey'
    GlaSameMet(i) ==
      LET gla_a == GlaHere' # GlaHere /\\ GlaMetOld(i)
          gla_b == gla_no' # gla_no /\\ GlaMoves(0) /\\ GlaMet(i)
      IN (gla_a = gla_b \\/ Assert(FALSE, <<"GLA_DIFFERS", i>>)) /\\ GlaMet(i)
    """

    same = [
      {"GlaLive.tla", "GlaLiveFair(gla_any) ==\n", old <> "GlaLiveFair(gla_any) ==\n"},
      {"GlaLive.tla", "<<GlaMet(i)>>", "<<GlaSameMet(i)>>"}
    ]

    {:finished, out} = again.("same", same)
    assert out =~ "No error has been found", String.slice(out, -2000, 2000)

    # control: the answer of the first step from a state is given for all of them
    first = [
      {"GlaLive.tla", "TLCGet(6).gla_to = gla_no' /\\ TLCGet(6).gla_from = gla_no",
       "TLCGet(6).gla_to # 0 /\\ gla_no' # gla_no /\\ TLCGet(6).gla_from = gla_no"}
    ]

    {:finished, out} = again.("first", first)
    assert {:property, _} = Output.parse(out).outcome
    {:finished, out} = again.("first_same", first ++ same)
    assert out =~ "GLA_DIFFERS"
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
