defmodule GlaPlus.Step187GlobalReconnectTest do
  @moduledoc """
  A connection ends while the name servers of `:global` exchange their
  names over it. What connects the nodes again is a process of `:global`
  (the "locker") that deletes its lock on the other node, and it does that
  only when its own name server has told it that the exchange is over. The
  model let the nodes connect at once, and let the two nodes exchange names
  with a third one while that request was still on its way
  (docs/STEP41.md, step 187; test/support/probes/global/reconnect_held.exs
  is what real nodes do).

  A program does not see the order as such. So each check here runs with an
  invariant of the kernel's own state, and then with a kernel that lacks
  the rule, where TLC has to find the state that must not be.
  The test of step 183 runs the traces of the same programs on real nodes.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, TLC}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 240_000
  @fix Fix.GlobalLate

  defp two do
    %{
      name: "global_reconnect_two",
      files: ["test/fixtures/global_late.ex"],
      nodes: [a: [:alice], c: [:carol]],
      clients: [alice: {@fix, :gives_up, [{:pid, :carol}]}, carol: {@fix, :idle, []}],
      keep_alive: [:alice, :carol],
      checks: []
    }
  end

  @random [runs: 600, depth: 200, seed: 37]
  defp three do
    %{
      name: "global_reconnect_three",
      files: ["test/fixtures/global_late.ex"],
      nodes: [a: [:alice], b: [:bob, :owner], c: [:carol]],
      clients: [
        alice: {@fix, :moves, [{:pid, :bob}, {:pid, :carol}]},
        bob: {@fix, :takes, [{:pid, :owner}]},
        owner: {@fix, :idle, []},
        carol: {@fix, :idle, []}
      ],
      connect_all: true,
      keep_alive: [:alice, :bob, :carol, :owner],
      clock: :quiet,
      bounds: %{max_int: 4001, max_timer_fires: 1},
      expect_exit: [owner: :killed],
      checks: [],
      search: {:random, Keyword.put(@random, :runs, 2)}
    }
  end

  # Both servers still have the other's last message to handle, and a step
  # of :global has connected the two nodes.
  @told """
  GlaRule == last.act = "connect" =>
    ~\\E gla_l, gla_k \\in sys.gnLate :
       /\\ gla_l.kind = "gn_own" /\\ gla_k.kind = "gn_own"
       /\\ gla_l.gn_at = gla_k.from /\\ gla_k.gn_at = gla_l.from
       /\\ {gla_l.gn_at, gla_l.from} \\in sys.conn
  """
  @at_once [
    {"GnCutDials(ex, lk, gla_closer, gla_told, gla_downs) ==\n  IF ",
     "GnCutDials(ex, lk, gla_closer, gla_told, gla_downs) ==\n  IF TRUE THEN {} ELSE IF "}
  ]

  # The locker of a node of this exchange waits for a third node's answer.
  # (The exchange that was cut can go on for the other nodes it is with.)
  @alone "GlaRule == sys.gnEx.on => ~\\E gla_b \\in sys.gn_busy : gla_b[1] \\in sys.gnEx.edge /\\ gla_b[2] \\notin sys.gnEx.edge\n"
  @not_busy [{"  /\\ ~\\E gla_b \\in sys.gn_busy : gla_b[1] \\in e\n", ""}]

  # The check of `dir` once more, with the rule as its only invariant
  defp rule(dir, name, rule, changes, opts \\ []) do
    to = dir <> "_" <> name
    File.rm_rf!(to)
    File.cp_r!(dir, to)
    change(to, "GlaKernel.tla", changes)

    change(to, "MC.tla", [
      {"\nGlaMinInt == ", "\n" <> rule <> "GlaRuleView == <<view, GlaRule>>\nGlaMinInt == "}
    ])

    # (a rule can ask `last`, which is not in the VIEW: what it says is)
    [head, _] = to |> Path.join("MC.cfg") |> File.read!() |> String.split("INVARIANTS\n")
    head = String.replace(head, "VIEW view\n", "VIEW GlaRuleView\n")

    File.write!(
      Path.join(to, "MC.cfg"),
      String.replace(head, "CHECK_DEADLOCK TRUE", "CHECK_DEADLOCK FALSE") <>
        "INVARIANTS\n  GlaRule\n"
    )

    {:finished, out} = TLC.run(to, [timeout: 200] ++ opts)
    File.rm_rf!(to)

    cond do
      out =~ "Invariant GlaRule is violated" -> :broken
      out =~ "Error:" -> flunk(String.slice(out, -2000, 2000))
      true -> :holds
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

  test "nothing of :global connects two nodes before one of their servers is done" do
    r = Check.run(two())
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert rule(r.dir, "now", @told, []) == :holds
    assert rule(r.dir, "at_once", @told, @at_once) == :broken
  end

  @tag :full
  test "nor three; and a locker that waits for one node exchanges names with no other" do
    # (a run or two of it: this is for the files. Some of the runs below end
    # with a locker that waits for ever, step 184.)
    r = Check.run(three())
    assert r.kind == :no_violation_found, Check.format(r)
    random = [simulate: @random]
    assert rule(r.dir, "now", @told, [], random) == :holds
    assert rule(r.dir, "at_once", @told, @at_once, random) == :broken
    assert rule(r.dir, "alone", @alone, [], random) == :holds
    assert rule(r.dir, "not_busy", @alone, @not_busy, random) == :broken
  end
end
