defmodule GlaPlus.Step188GlobalResolverNodeTest do
  @moduledoc """
  The default resolver of `:global` runs on the node of the process that
  the smaller of the two nodes has the name for, and that node waits for its
  answer. The model let the smaller node have the result before the loser
  was killed on its own node, and never lost a kill with the connection it
  was sent over (docs/STEP41.md, step 188;
  test/support/probes/global/resolver_node.exs is what real nodes do).

  After a cut the locker of a node connects when its own name server has
  told it that the exchange is over. Step 187 has that for the two nodes of
  the exchange with the last message on its way. Here: when a resolver has
  decided and there is no such message, and for the connection to a third
  node (test/support/probes/global/early_connection.exs). A program does not
  see the order as such, so these are invariants of the kernel's state.

  Each check runs once more with a kernel that lacks the rule, where TLC has
  to find the opposite.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, TLC}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 240_000
  @fix Fix.GlobalResolverNode

  defp two(name, alice, carol, opts) do
    Map.merge(
      %{
        name: "global_resolver_node_" <> name,
        files: ["test/fixtures/global_resolver_node.ex"],
        nodes: [a: [:alice, :bob], c: [:carol, :dave]],
        clients: [
          alice: {@fix, elem(alice, 0), elem(alice, 1)},
          bob: {@fix, :idle, []},
          carol: {@fix, elem(carol, 0), elem(carol, 1)},
          dave: {@fix, :idle, []}
        ],
        keep_alive: [:alice, :bob, :carol, :dave],
        expect_exit: [carol: :killed],
        clock: :quiet,
        bounds: %{max_int: 2001, max_timer_fires: 2},
        checks: []
      },
      Map.new(opts)
    )
  end

  defp crossed do
    two("crossed", {:gives_other, [{:pid, :carol}, {:pid, :bob}]}, {:answers, [{:pid, :bob}]},
      finally: [{@fix, :no_answer}]
    )
  end

  defp seen do
    two("seen", {:sees_and_cuts, [{:pid, :carol}]}, {:names_two, [{:pid, :dave}]},
      finally: [{@fix, :is_killed}]
    )
  end

  defp at_once, do: two("at_once", {:cuts_at_once, [{:pid, :carol}]}, {:takes_too, []}, [])

  @random [runs: 600, depth: 200, seed: 1]
  defp three do
    %{
      name: "global_resolver_node_three",
      files: ["test/fixtures/global_resolver_node.ex"],
      nodes: [a: [:alice], b: [:bob], c: [:carol]],
      clients: [
        alice: {@fix, :loses_third, [{:pid, :bob}, {:pid, :carol}]},
        bob: {@fix, :idle, []},
        carol: {@fix, :idle, []}
      ],
      connect_all: true,
      keep_alive: [:alice, :bob, :carol],
      clock: :quiet,
      bounds: %{max_int: 2001, max_timer_fires: 1},
      checks: [],
      search: {:random, Keyword.put(@random, :runs, 2)}
    }
  end

  @not_waiting [{"     /\\ ~\\E d \\in sys.doomed : GnCalled(ex, d)\n", ""}]
  @never_lost [
    {"gla_nokill(d) == GnKillOver(d, gla_lk) /\\ ", "gla_nokill(d) == FALSE /\\ "}
  ]

  # Carol's death witnesses the decision. In this two-node exchange each
  # server puts its peer in gnKnown when it applies the names. CutLink leaves
  # that pair there until GnNodedown removes it along with the pending
  # nodedown. GnDown can already have removed the remote name by then.
  @decided """
  GlaRule == ~(/\\ last.act = "connect"
               /\\ ~Alive(carol) /\\ status[carol].reason = TAtom("killed")
               /\\ GnPairs(GlaNodes) \\subseteq sys.gnDowns /\\ sys.gnKnown = {})
  """
  # What the rule had until step 217 took for that as well: both servers have
  # applied the names, their lockers have been told, and the connection goes
  # while these still have to delete their locks. That connects, with both
  # nodedowns unread (test/support/probes/global/applied_then_cut.exs).
  @applied """
  GlaRule == ~(/\\ last.act = "connect"
               /\\ ~Alive(carol) /\\ status[carol].reason = TAtom("killed")
               /\\ GnPairs(GlaNodes) \\subseteq sys.gnDowns /\\ GnPairs(GlaNodes) \\subseteq sys.gnKnown)
  """
  @no_decision [{"GnDecided(ex, lk) == ex.on", "GnDecided(ex, lk) == FALSE /\\ ex.on"}]

  # The two are cut a second time, and a server still has the last message
  # of the first exchange. Nothing is to connect them yet.
  @twice """
  GlaRule == (/\\ last.act \\in {"run", "receive"} /\\ Len(last.out) > 1 /\\ last.out[1] = "sys"
              /\\ last.out[2] = "disconnect" /\\ \\E gla_l \\in sys.gnLate : gla_l.kind = "gn_own") =>
    sys.connecting = {}
  """
  @again_at_once [
    {"  THEN {<<d[1], d[2], \"gn_again\">>",
     "  THEN IF TRUE THEN {} ELSE {<<d[1], d[2], \"gn_again\">>"},
    {"gla_l.kind = \"gn_told\" /\\ gla_l.gn_at \\in lk", "gla_l.gn_at \\in lk"}
  ]

  # Somebody has cut the connection of an end of an exchange to a third
  # node that it lists. This end has not applied the names, the other one
  # has. Nothing is to connect it to the third one yet.
  @third """
  GlaRule == (/\\ last.act \\in {"run", "receive"} /\\ Len(last.out) > 1 /\\ last.out[1] = "sys"
              /\\ last.out[2] = "disconnect" /\\ sys.gnEx.on /\\ sys.gnEx.phase = "apply"
              /\\ ~(sys.gnEx.edge \\subseteq sys.gnEx.todo)) =>
    ~\\E gla_e \\in sys.gnEx.edge \\cap sys.gnEx.todo :
       \\E gla_x \\in GnKnownOf(sys, gla_e) \\ sys.gnEx.edge :
          /\\ <<gla_e, gla_x>> \\in sys.gnDowns /\\ {gla_e, gla_x} \\in sys.connecting
  """
  @no_third [
    {"GnThirdDials(ex, lk) ==\n  {", "GnThirdDials(ex, lk) ==\n  IF TRUE THEN {} ELSE {"}
  ]

  # The check of `dir` once more with another kernel, and with `rule` as
  # its only invariant if there is one.
  defp again(dir, name, changes, rule \\ nil, opts \\ []) do
    to = dir <> "_" <> name
    File.rm_rf!(to)
    File.cp_r!(dir, to)
    change(to, "GlaKernel.tla", changes)

    if rule do
      change(to, "MC.tla", [{"\nGlaMinInt == ", "\n" <> rule <> "GlaMinInt == "}])
      [head, _] = to |> Path.join("MC.cfg") |> File.read!() |> String.split("INVARIANTS\n")

      # These rules inspect last, which the ordinary VIEW discards.
      head = String.replace(head, ~r/^VIEW .*\n/m, "")

      File.write!(
        Path.join(to, "MC.cfg"),
        String.replace(head, "CHECK_DEADLOCK TRUE", "CHECK_DEADLOCK FALSE") <>
          "INVARIANTS\n  GlaRule\n"
      )
    end

    {:finished, out} = TLC.run(to, [timeout: 200] ++ opts)
    File.rm_rf!(to)

    case Regex.run(~r/Invariant (\w+) is violated/, out) do
      [_, name] -> {:broken, name}
      nil -> if out =~ "Error:", do: flunk(String.slice(out, -2000, 2000)), else: :holds
    end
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

  test "a process that the resolver has killed on its own node does not answer any more" do
    r = Check.run(crossed())
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert {:broken, _} = again(r.dir, "not_waiting", @not_waiting)
  end

  test "a kill that is on its way over a connection can be lost with it" do
    r = Check.run(seen())
    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "Fix.GlobalResolverNode.is_killed/1"
    assert again(r.dir, "never_lost", @never_lost) == :holds
  end

  @tag :full
  test "after a decision nobody connects the two before one of their servers is done" do
    r = Check.run(at_once())
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert again(r.dir, "now", [], @decided) == :holds
    assert {:broken, "GlaRule"} = again(r.dir, "no_decision", @no_decision, @decided)
    assert {:broken, "GlaRule"} = again(r.dir, "applied", [], @applied)
  end

  @tag :full
  test "nor when the two are cut a second time meanwhile" do
    r = Check.run(two("twice", {:cuts_twice, [{:pid, :carol}]}, {:takes_too, []}, []))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert again(r.dir, "now", [], @twice) == :holds
    assert {:broken, "GlaRule"} = again(r.dir, "again_at_once", @again_at_once, @twice)
  end

  @tag :full
  test "nor an end of an exchange to a third node" do
    r = Check.run(three())
    assert r.kind == :no_violation_found, Check.format(r)
    random = [simulate: @random]
    assert again(r.dir, "now", [], @third, random) == :holds
    assert {:broken, "GlaRule"} = again(r.dir, "no_third", @no_third, @third, random)
  end
end
