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

  # Start at the end of an exchange. An answer to the old session may
  # erase b's name on a before alice looks it up. In the other order she
  # sees it. The two in_sync messages have nothing left to change.
  @tag :full
  test "collecting ends can defer silent discards, but not a late answer" do
    scenario = %{
      name: "session_discards",
      # Keep the two configurations separate even with GLA_SHARE_TLC set.
      workers: 2,
      files: ["test/fixtures/global_sessions.ex"],
      nodes: [a: [:alice], b: [:bob], c: [:carol]],
      clients: [
        alice: {@fix, :knows_name, []},
        bob: {@fix, :idle, [nil, nil]},
        carol: {@fix, :idle, [nil, nil]}
      ],
      connect_all: true,
      keep_alive: [:alice, :bob, :carol],
      observe: {@fix, :answer},
      checks: []
    }

    quiet = Check.prepare!(Map.put(scenario, :clock, :quiet))
    refute File.read!(Path.join(quiet, "outcomes.cfg")) =~ "GlaGather <-"

    dir = Check.prepare!(scenario)
    full = File.read!(Path.join(dir, "MC.cfg"))
    ends = File.read!(Path.join(dir, "outcomes.cfg"))
    refute full =~ "GlaGather <-"
    assert ends =~ "GlaGather <-"

    init = ~S"""
    sys    = [SysInit EXCEPT
              !.gn = GnUpdate({}, GlaNodes, TAtom("n"), bob, GnDefault),
              !.gn_ack = {<<TAtom("a"), TAtom("b")>>, <<TAtom("b"), TAtom("c")>>},
              !.gn_cancel = {<<TAtom("c"), TAtom("b")>>},
              !.gn_in = {<<TAtom("a"), TAtom("c")>>, <<TAtom("a"), TAtom("b")>>}]
    """

    change(dir, "GlaKernel.tla", [{"sys    = SysInit\n", init}])

    run = fn config ->
      {:finished, raw} = TLC.run(dir, config: config)
      result = GlaPlus.TLC.Output.parse(raw)
      assert result.outcome == :no_error, raw
      send(self(), {:generated, result.stats.generated})
      {MapSet.new(result.terminals), result.stats.distinct}
    end

    {answers, all} = run.("MC.cfg")
    assert_received {:generated, generated}
    assert MapSet.size(answers) == 2
    {^answers, fewer} = run.("outcomes.cfg")
    assert fewer < all

    change(dir, "GlaKernel.tla", [{"GlaGather /\\ ~gla_erases(d)", "FALSE"}])
    {^answers, extra} = run.("outcomes.cfg")
    assert extra > fewer

    change(dir, "GlaKernel.tla", [{"GnErase(gla_soon) ==\n", "GnErase(gla_soon) == FALSE /\\\n"}])
    {missing, _} = run.("outcomes.cfg")
    assert MapSet.size(missing) == 1

    # The ordinary search does not see the conditions of the reduction: no
    # step twice either, which would change the runs of a random search.
    ordinary = fn first, second ->
      dir = Check.prepare!(scenario)
      change(dir, "GlaKernel.tla", [{"sys    = SysInit\n", init}, first, second])
      {:finished, raw} = TLC.run(dir, config: "MC.cfg")
      result = GlaPlus.TLC.Output.parse(raw)
      assert result.outcome == :no_error, raw
      assert {MapSet.new(result.terminals), result.stats.distinct} == {answers, all}
      result.stats.generated
    end

    acked =
      "IF GlaGather /\\ <<d[2], d[1]>> \\in sys.gn_cancel /\\ ~gla_erases(d) THEN FALSE ELSE TRUE"

    cancelled = "IF GlaGather /\\ ~gla_erases(d) THEN FALSE ELSE TRUE"
    assert ordinary.({acked, "TRUE"}, {cancelled, "TRUE"}) == generated

    assert ordinary.(
             {acked, "~GlaGather \\/ <<d[2], d[1]>> \\notin sys.gn_cancel \\/ gla_erases(d)"},
             {cancelled, "~GlaGather \\/ gla_erases(d)"}
           ) > generated
  end

  # a and b are exchanging names. a calls the owner's resolver on c.
  # Each link has a different role even though none of the cuts kills
  # the worker at c. Inspect the decision before a reconnect can race it.
  @tag :full
  test "a cut during a resolver RPC can end the exchange, fail the RPC or leave it alone" do
    dir = Check.prepare!(joins("resolver_rpc", :idle))

    change(dir, "GlaKernel.tla", [
      {"sys    = SysInit\n",
       ~S"""
       sys    = [SysInit EXCEPT
                 !.gnEx = [GnExOff EXCEPT !.on = TRUE, !.phase = "resolve",
                           !.edge = {TAtom("a"), TAtom("b")}, !.ga = {TAtom("c")}],
                 !.gnResolver = [worker |-> carol, name |-> TAtom("n"),
                                 hi |-> [pid |-> bob, method |-> GnDefault]]]
       """}
    ])

    change(dir, "MC.tla", [
      {"EXTENDS GlaKernel\n",
       ~S"""
       EXTENDS GlaKernel
       NoStep == FALSE /\ UNCHANGED sys
       ResolverCuts ==
         LET ab == CutLink({TAtom("a"), TAtom("b")}, TAtom("a"))
             ac == CutLink({TAtom("a"), TAtom("c")}, TAtom("a"))
             bc == CutLink({TAtom("b"), TAtom("c")}, TAtom("b"))
         IN /\ ab.gn_abort = {} /\ ac.gn_abort = {} /\ bc.gn_abort = {}
            /\ ~ab.gnEx.on /\ ab.gnResolver.worker = NoProc
            /\ ac.gnEx.on /\ ac.gnResolver.worker = NoProc
            /\ ac.gnEx.dec = {[name |-> TAtom("n"), pid |-> bob, method |-> GnDefault]}
            /\ bc.gnEx.on /\ bc.gnResolver.worker = carol /\ bc.gnEx.dec = {}
       """}
    ])

    [head, _] = dir |> Path.join("MC.cfg") |> File.read!() |> String.split("NEXT Next")

    File.write!(
      Path.join(dir, "MC.cfg"),
      head <> "NEXT NoStep\nCHECK_DEADLOCK FALSE\nINVARIANT ResolverCuts\n"
    )

    {:finished, out} = TLC.run(dir)
    assert out =~ "No error has been found", String.slice(out, -2000, 2000)
  end

  defp lookup(name) do
    joins(name, :idle)
    |> Map.delete(:clock)
    |> Map.merge(%{
      workers: 2,
      clients: [
        alice: {@fix, :knows_name, []},
        bob: {@fix, :idle, [nil, nil]},
        carol: {@fix, :idle, [nil, nil]}
      ],
      observe: {@fix, :answer}
    })
    |> Check.prepare!()
  end

  defp lookup_ends(dir, config) do
    {:finished, raw} = TLC.run(dir, config: config)
    result = GlaPlus.TLC.Output.parse(raw)
    assert result.outcome == :no_error, raw
    {MapSet.new(result.terminals), result.stats.distinct}
  end

  # A late in_sync to a peer that is known and a DOWN for the same
  # name. The name can still be read until GnDown, even while the last
  # nodedown is waiting. The delayed in_sync can do nothing.
  @tag :full
  test "settled exchanges keep both orders of the lookup and the DOWN" do
    dir = lookup("settled")

    change(dir, "GlaKernel.tla", [
      {"sys    = SysInit\n",
       ~S"""
       sys    = [SysInit EXCEPT
                 !.gn = {[site |-> TAtom("a"), name |-> TAtom("n"), pid |-> bob,
                          method |-> GnDefault, gone |-> TRUE]},
                 !.gnDowns = {<<TAtom("a"), TAtom("b")>>},
                 !.gnRemoving = {<<TAtom("a"), TAtom("b")>>},
                 !.gn_in = {<<TAtom("a"), TAtom("c")>>}]
       """}
    ])

    {answers, _} = lookup_ends(dir, "MC.cfg")
    assert MapSet.size(answers) == 2
    assert {^answers, _} = lookup_ends(dir, "outcomes.cfg")

    change(dir, "GlaKernel.tla", [
      {"Remote(p, e.pid) \\/ Alive(e.pid)", "~e.gone /\\ (Remote(p, e.pid) \\/ Alive(e.pid))"}
    ])

    {missing, _} = lookup_ends(dir, "outcomes.cfg")
    assert MapSet.size(missing) == 1
  end

  # Start at a pending nodedown on a while b joins a and c. The order
  # of the name exchange and the nodedown can leave different in_sync
  # messages for the same settled session. Compare with GlaGather alone
  # as well as with the ordinary search, so the saving has to be GnPack's.
  @tag :full
  test "packing settled exchanges merges states and preserves both ends" do
    dir = lookup("pack")

    change(dir, "GlaKernel.tla", [
      {"sys    = SysInit\n",
       ~S"""
       sys    = [SysInit EXCEPT
                 !.gnKnown = GnPairs({TAtom("a"), TAtom("c")}),
                 !.gnFresh = GnPairs({TAtom("a"), TAtom("b")}) \cup GnPairs({TAtom("b"), TAtom("c")}),
                 !.gnDowns = {<<TAtom("a"), TAtom("c")>>},
                 !.gnRemoving = {<<TAtom("a"), TAtom("c")>>},
                 !.gn = {[site |-> TAtom("a"), name |-> TAtom("n"), pid |-> carol,
                          method |-> GnDefault, gone |-> TRUE]}]
       """}
    ])

    File.cp!(Path.join(dir, "outcomes.cfg"), Path.join(dir, "gather.cfg"))
    change(dir, "gather.cfg", [{"  GlaPack <- GlaPackOn\n", ""}])

    {answers, _} = lookup_ends(dir, "MC.cfg")
    assert MapSet.size(answers) == 2
    {^answers, gathered} = lookup_ends(dir, "gather.cfg")
    {^answers, packed} = lookup_ends(dir, "outcomes.cfg")
    assert packed < gathered
  end

  @tag :full
  test "another explicit cut after packing repeats the search without the reduction" do
    scenario =
      joins("reopened", :only_cuts)
      |> Map.delete(:clock)
      |> Map.merge(%{
        workers: 2,
        clients: [
          alice: {@fix, :only_cuts, [nil, {:pid, :carol}]},
          bob: {@fix, :idle, [nil, nil]},
          carol: {@fix, :idle, [nil, nil]}
        ],
        invariants: [{@fix, :never}],
        observe: {@fix, :answer}
      })

    # The first exchange has already settled. A cut after an ignored
    # in_sync must be tried again even if the reduced search saw ends.
    init = ~S"""
    sys    = GnPack([SysInit EXCEPT !.gn_in = {<<TAtom("a"), TAtom("c")>>}])
    """

    GlaPlus.Fuzz.Race.with_kernel({init, "sys    = SysInit\n"}, fn ->
      r = Check.run(scenario)
      assert r.kind == :counterexample, Check.format(r)
      assert Enum.map(r.stats.tlc_runs, &elem(&1, 0)) == ["MC", "outcomes", "unpacked"]
      assert r.terminals == [{:ok, true}], Check.format(r)
    end)
  end
end
