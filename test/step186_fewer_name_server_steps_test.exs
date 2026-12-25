defmodule GlaPlus.Step186FewerNameServerStepsTest do
  @moduledoc """
  Two things the kernel leaves out of a check with `:global` and cuts
  (docs/STEP41.md, step 186). A late message of a name server that changes
  nothing goes only when a run could end, not at any moment (`GnNoneDue`).
  And an exchange of names that every node has applied keeps no names
  (`GnExDone`).

  Neither may lose or add anything a program can see. So the same check
  runs with a kernel that has neither, and the states of the two runs are
  compared, all but these messages and names. Two kernels that leave out
  too much show that the comparison notices it.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, TLC}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 240_000
  @fix Fix.GlobalSessions

  defp joins(name, fun) do
    %{
      name: "fewer_steps_" <> name,
      files: ["test/fixtures/global_sessions.ex"],
      nodes: [a: [:alice], b: [:bob], c: [:carol]],
      clients: [
        alice: {@fix, fun, [{:pid, :bob}, {:pid, :carol}]},
        bob: {@fix, :owns, [{:pid, :alice}, {:pid, :carol}]},
        carol: {@fix, :idle, [{:pid, :alice}, {:pid, :bob}]}
      ],
      connect_all: true,
      keep_alive: [:alice, :bob, :carol],
      clock: :quiet,
      bounds: %{max_int: 8001, max_timer_fires: 5},
      checks: []
    }
  end

  defp cut do
    %{
      name: "fewer_steps_cut",
      files: ["test/fixtures/global_late.ex"],
      nodes: [a: [:alice], c: [:carol]],
      clients: [
        alice: {Fix.GlobalLate, :gives_up, [{:pid, :carol}]},
        carol: {Fix.GlobalLate, :idle, []}
      ],
      keep_alive: [:alice, :carol],
      checks: []
    }
  end

  @keeps ~s(ELSE [ex EXCEPT !.phase = "unlock", !.dec = {}, !.ops = {}, !.adda = {}, !.addb = {}])
  # the kernel without either
  @before [
    {"\n  \\/ GnExchange(FALSE)\n", "\n  \\/ GnExchange(TRUE)\n"},
    {@keeps, ~s(ELSE [ex EXCEPT !.phase = "unlock"])}
  ]
  # the messages stay for ever
  @never [{"GnNoneDue == /\\ ", "GnNoneDue == /\\ FALSE /\\ "}]
  # the lists of nodes go when the two ends have applied them, and a third
  # node has not
  @early [
    {"GnExDone(ex) == IF ex.todo # {} THEN ex\n",
     "GnExDone(ex) == IF ex.todo # {} THEN (IF ex.todo \\cap ex.edge = {} THEN [ex EXCEPT !.adda = {}, !.addb = {}] ELSE ex)\n"}
  ]

  # Every state of the check in `dir`, without what may differ, as
  # `{state, whether the run has ended there}`, and how many there were.
  defp states(dir, name, changes) do
    to = dir <> "_" <> name
    File.rm_rf!(to)
    File.cp_r!(dir, to)

    change(to, "GlaKernel.tla", changes)

    change(to, "MC.tla", [
      {"\nGlaMinInt == ",
       """

       GlaSeenSys == [sys EXCEPT !.gn_in = {}, !.gn_ack = {}, !.gn_cancel = {},
                        !.gnEx = IF @.phase # "unlock" THEN @
                                 ELSE [@ EXCEPT !.dec = {}, !.ops = {}, !.adda = {}, !.addb = {}]]
       GlaSeen == PrintT("GLA_SEEN" \\o ToString(<<Ended, status, st, frame, mbox, result, refc, heap, halt, GlaSeenSys>>))
       GlaMinInt == \
       """
       |> String.trim_trailing("\n")}
    ])

    [head, _] = to |> Path.join("MC.cfg") |> File.read!() |> String.split("INVARIANTS\n")
    File.write!(Path.join(to, "MC.cfg"), head <> "INVARIANTS\n  GlaSeen\n")

    {:finished, out} = TLC.run(to, timeout: 200)
    assert out =~ "No error has been found", String.slice(out, -2000, 2000)
    lines = for "\"GLA_SEEN" <> state <- String.split(out, "\n"), do: state
    File.rm_rf!(to)
    {length(lines), MapSet.new(lines)}
  end

  defp change(dir, file, changes) do
    path = Path.join(dir, file)

    text =
      Enum.reduce(changes, File.read!(path), fn {from, to}, text ->
        assert [_, _] = String.split(text, from), "#{inspect(from)} is not there once in #{file}"
        String.replace(text, from, to)
      end)

    File.write!(path, text)
  end

  defp same(scenario) do
    r = Check.run(scenario)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    {fewer, now} = states(r.dir, "now", [])
    {more, before} = states(r.dir, "before", @before)
    assert MapSet.equal?(now, before)
    assert fewer < more
    {r, before}
  end

  test "a cut during an exchange: the same states, without those that differ in a message" do
    same(cut())
  end

  @tag :full
  test "a node that joins two others: the same states; a kernel that leaves out more loses some" do
    {r, before} = same(joins("in_turn", :joins_in_turn))

    for {name, changes} <- [never: @never, early: @early] do
      {_, states} = states(r.dir, to_string(name), changes)
      ends = fn set -> set |> Enum.filter(&String.starts_with?(&1, "<<TRUE")) |> MapSet.new() end
      lost = MapSet.difference(ends.(before), ends.(states))
      assert MapSet.size(lost) > 0, "#{name}: no end of a run is lost"
    end
  end

  @tag :full
  test "a node that joins two others at once: the same states" do
    same(joins("at_once", :joins_both))
  end
end
