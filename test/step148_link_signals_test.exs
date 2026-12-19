defmodule GlaPlus.Step148LinkSignalsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}

  @moduletag :tlc
  @moduletag timeout: 300_000
  @file_ "test/fixtures/link_signals.ex"
  @fix Fix.LinkSignals

  defp local(name, clients, who, async) do
    outcomes("#{name}_#{async}", clients, who, %{async_signals: async})
  end

  defp outcomes(name, clients, who, opts) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "link_signals_#{name}",
            files: [@file_],
            clients: clients,
            keep_alive: Keyword.keys(clients),
            checks: [:one_outcome]
          },
          opts
        )
      )

    assert (r.kind == :pass and r.exhaustive) or
             {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    for terminal <- r.terminals, into: MapSet.new() do
      {:ok, value} = Map.fetch!(terminal, who)
      value
    end
  end

  for action <- [:link, :unlink, :relink] do
    test "local #{action} can lag behind registration but precedes a later message" do
      action = unquote(action)
      clients = [alice: {@fix, :change, [{:pid, :bob}, action]}, bob: {@fix, :inspect_link, []}]
      linked = unquote(action != :unlink)

      assert local(action, clients, :bob, true) ==
               MapSet.new([{:early, linked}, {true, linked}, {false, linked}])

      assert local(action, clients, :bob, false) ==
               MapSet.new([{:early, linked}, {linked, linked}])
    end
  end

  test "unlink after spawn_link leaves the child's half until delivery" do
    assert local(:spawn, [alice: {@fix, :unlink_child, []}], :alice, true) ==
             MapSet.new([{:early, false}, {true, false}, {false, false}])
  end

  test "a local link can arrive after the process has exited" do
    clients = [alice: {@fix, :await_exit, [{:pid, :bob}]}, bob: {@fix, :finish, []}]

    assert outcomes(:exit, clients, :alice, %{
             async_signals: true,
             keep_alive: [:alice],
             expect_exit: [bob: :shutdown]
           }) == MapSet.new([:noproc, :shutdown])
  end

  test "a real exit with reason noconnection can end the next link" do
    clients = [
      alice: {@fix, :relink, [{:pid, :carol}]},
      bob: {@fix, :notify, [{:pid, :alice}, {:pid, :carol}]},
      carol: {@fix, :worker, []}
    ]

    assert outcomes(:relink_remote, clients, :alice, %{
             nodes: [a: [:alice], b: [:bob], c: [:carol]],
             keep_alive: [:alice, :bob],
             expect_exit: [carol: :noconnection]
           }) ==
             MapSet.new([{:none, :noproc}, {:none, :noconnection}, {:noconnection, :noproc}])
  end

  for how <- [:monitor, :link] do
    test "an exit with reason noconnection follows the last send (#{how})" do
      scenario =
        Scenario.new(%{
          name: "link_signals_#{unquote(how)}",
          files: [@file_],
          clients: [
            alice: {@fix, :watch, [{:pid, :bob}, {:pid, :carol}, unquote(how)]},
            bob: {@fix, :last, [{:pid, :alice}]},
            carol: {@fix, :first, []}
          ],
          nodes: [left: [:alice, :carol], right: [:bob]],
          registered: [:carol],
          keep_alive: [:alice, :carol],
          expect_exit: [bob: :noconnection],
          checks: [:one_outcome]
        })

      r = Check.run(scenario)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert [%{alice: {:ok, {:over, :noconnection}}, carol: {:ok, :last}}] = r.terminals

      s = %{scenario | name: scenario.name <> "_replay", checks: [], finally: [{@fix, :missed}]}
      failure = Check.run(s)
      assert failure.property == "Fix.LinkSignals.missed/1", Check.format(failure)
      path = Path.join(failure.dir, "replay.exs")
      File.write!(path, Replay.script(failure, s))
      {out, status} = System.cmd("elixir", [Path.expand(path)], stderr_to_stdout: true)
      assert {status, List.last(String.split(out, "\n", trim: true))} == {0, "REPRODUCED"}, out
    end
  end

  test "repeated links to a dead pid bound pending noproc replies" do
    r =
      Check.run(%{
        name: "link_signals_repeated",
        files: [@file_],
        clients: [alice: {@fix, :repeated_links, []}],
        async_signals: true,
        bounds: %{max_mailbox: 1}
      })

    assert r.kind == :inconclusive and r.reason =~ "mailbox bound exceeded at alice",
           Check.format(r)
  end
end
