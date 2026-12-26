defmodule GlaPlus.Step198LeadsToTest do
  @moduledoc """
  `leads_to:` (step 198): in every fair run a state in which one predicate
  of the view is true is followed by one in which another is, or is one.
  `Laws.answered/1` is built on it. What a fair run is, is `GlaFair` in
  GlaKernel.tla, as for `eventually:` (test/step192_eventually_test.exs).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Diagnosis, Laws, Replay, Scenario}

  @moduletag :tlc
  @moduletag timeout: 600_000
  @fix Fix.LeadsTo

  defp scenario(name, opts) do
    Map.merge(
      %{name: "leads_to_" <> name, files: ["test/fixtures/leads_to.ex"], timeout: 200},
      Map.new(opts)
    )
  end

  defp desk(name, mode, opts) do
    scenario(
      name,
      Keyword.merge(
        [
          servers: [desk: {Fix.LeadsTo.Desk, mode}],
          clients: [alice: {@fix, :post, [{:pid, :desk}, [:a, :b]]}]
        ],
        opts
      )
    )
  end

  defp followed(id), do: {{@fix, :asked, [id]}, {@fix, :answered, [id]}}

  describe "leads_to:" do
    test "a server that answers every request" do
      r = Check.run(desk("answers", :answers, leads_to: [followed(:a), followed(:b)]))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.loop == nil
    end

    test "one that drops every second request: the run ends with it open" do
      scenario =
        desk("drops", :drops_second,
          leads_to: [{{@fix, :always}, {@fix, :always}}, {{@fix, :open}, {@fix, :closed}}]
        )

      r = Check.run(scenario)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.LeadsTo.open/1 leads to Fix.LeadsTo.closed/1"
      assert r.loop == nil

      # (the first request was open too, and was answered: the step is the
      # one that takes the second)
      assert %{kind: :leads_to, index: 3, function: :open, to: {@fix, :closed, []}, step: n} =
               r.violated

      assert Enum.find(r.trace, &(&1.n == n)).text =~ "{:ask, :b}"

      assert r.reason =~
               "Fix.LeadsTo.open/1 is true after step #{n - 1}, and Fix.LeadsTo.closed/1 is true neither there nor in any later state of a run that has ended"

      # neither a script nor a diagnosis
      assert_raise ArgumentError, ~r/of leads_to: .* something never happens/, fn ->
        Replay.script(r, scenario)
      end

      assert {:error, text} = Diagnosis.run(r, scenario)
      assert text =~ "of leads_to:"
    end

    test "one that puts a request off for ever: a cycle" do
      r =
        Check.run(
          desk("defers", :defers,
            clients: [alice: {@fix, :post, [{:pid, :desk}, [:a]]}],
            leads_to: [followed(:a)]
          )
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.reason =~ "a run that never ends"
      assert r.reason =~ "Fix.LeadsTo.asked/2 was given [:a]"
      assert r.loop
      assert Enum.any?(r.trace, &(&1.n >= r.loop and &1.text =~ "{:later, :a}"))
      assert Check.format(r) =~ "from here the run goes back to step #{r.loop - 1}"
    end

    test "what is true at the start" do
      r = Check.run(desk("start", :answers, leads_to: [{{@fix, :always}, {@fix, :never}}]))
      assert r.kind == :counterexample, Check.format(r)
      assert r.violated.step == 1
      assert r.reason =~ "Fix.LeadsTo.always/1 is true at the start (step 0)"
    end

    test "a first predicate that is never true is no pass" do
      r = Check.run(desk("vacuous", :answers, leads_to: [followed(:a), followed(:c)]))
      assert r.kind == :not_covered, Check.format(r)
      assert r.reason =~ "no run reached Fix.LeadsTo.asked/2, given [:c] (leads_to:"
      refute r.reason =~ "[:a]"
      assert Check.format(r) =~ "not a pass"
    end

    test "a run that a bound cuts off: inconclusive" do
      # a budget of timers
      r =
        Check.run(
          desk("budget", :timer,
            clients: [alice: {@fix, :post, [{:pid, :desk}, [:a]]}],
            bounds: %{max_timer_fires: 0},
            leads_to: [followed(:a)]
          )
        )

      assert r.kind == :inconclusive, Check.format(r)
      assert r.reason =~ "leads_to: no run makes Fix.LeadsTo.answered/2 true within the bounds"
      assert r.reason =~ "max_timer_fires: 0"

      # a full mailbox
      r =
        Check.run(desk("mailbox", :answers, bounds: %{max_mailbox: 1}, leads_to: [followed(:a)]))

      assert r.kind == :inconclusive, Check.format(r)
      assert r.reason =~ "mailbox bound exceeded"
    end

    test "a random search, and an entry that is no pair of functions, are refused" do
      s = desk("random", :answers, leads_to: [followed(:a)])
      message = ~r/search: {:random, ...} cannot be used with leads_to:/

      assert_raise ArgumentError, message, fn ->
        Scenario.new(Map.put(s, :search, {:random, runs: 10}))
      end

      for bad <- [[{@fix, :open}], [{{@fix, :open}, "Closed"}], followed(:a)] do
        assert_raise ArgumentError, ~r/leads_to: takes a list of pairs/, fn ->
          Scenario.new(Map.put(s, :leads_to, bad))
        end
      end
    end
  end

  describe "Laws.answered/1" do
    # (with a process that never ends: a call that waits for ever is a
    # deadlock without one, which every check finds)
    defp calls(name, mode, opts) do
      Check.run(
        scenario(
          "answered_" <> name,
          Keyword.merge(
            [
              servers: [server: {Fix.LeadsTo.Server, mode}],
              clients: [
                alice: {@fix, :ask, [{:pid, :server}]},
                bob: {@fix, :ask, [{:pid, :server}]},
                tim: {@fix, :ticker, []}
              ],
              leads_to: Laws.answered(server: [:alice, :bob])
            ],
            opts
          )
        )
      )
    end

    defp one(fun), do: [alice: {@fix, fun, [{:pid, :server}]}, tim: {@fix, :ticker, []}]

    test "a server that answers, at once and later" do
      for mode <- [:answers, :late] do
        r = calls("#{mode}", mode, [])
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      end
    end

    test "a server that drops every second call" do
      r = calls("drops", :drops_second, [])
      assert r.kind == :counterexample, Check.format(r)
      assert %{kind: :leads_to, function: :call_taken, args: [:server, who], step: n} = r.violated
      assert who in [:alice, :bob]
      step = Enum.find(r.trace, &(&1.n == n))
      assert step.proc == "server" and step.text =~ ":ask"
      assert r.loop
    end

    test "a caller that dies before the answer" do
      r =
        calls("killed", :forgets,
          clients: one(:ask) ++ [eve: {@fix, :kill, [{:pid, :alice}]}],
          expect_exit: [alice: :killed],
          leads_to: Laws.answered(server: [:alice])
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    test "a server that ends instead, also in the step in which it takes the call" do
      opts = [clients: one(:ask), leads_to: Laws.answered(server: [:alice])]
      r = calls("stops", :stops, opts ++ [keep_alive: [:alice]])
      assert r.kind == :counterexample, Check.format(r)
      assert Enum.find(r.trace, &(&1.n == r.violated.step)).proc == "server"

      # (a caller that catches the exit and then ends is gone too)
      r = calls("stops_both", :stops, opts)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    test "a call that times out: the caller is gone, if it does" do
      opts = [
        clients: one(:ask_in_time),
        bounds: %{max_call_timeouts: 1},
        leads_to: Laws.answered(server: [:alice])
      ]

      r = calls("in_time", :late, opts)
      assert r.kind == :pass, Check.format(r)

      # (it need not)
      r = calls("not_in_time", :forgets, opts)
      assert r.kind == :counterexample, Check.format(r)
    end

    @tag :full
    test "a gen_statem" do
      for {mode, kind} <- [answers: :pass, postpones: :counterexample, stops: :counterexample] do
        r =
          calls("machine_#{mode}", nil,
            servers: [],
            statems: [server: {Fix.LeadsTo.Machine, mode}],
            clients: one(:ask_machine),
            keep_alive: [:alice],
            leads_to: Laws.answered(server: [:alice])
          )

        assert r.kind == kind, Check.format(r)
      end
    end

    @tag :full
    test "between two nodes" do
      for {name, mode, kind} <- [
            {"far", :late, :pass},
            {"far_forgets", :forgets, :counterexample}
          ] do
        r =
          calls(name, mode,
            nodes: [left: [:alice, :tim], right: [:server]],
            clients: one(:ask),
            leads_to: Laws.answered(server: [:alice])
          )

        assert r.kind == kind, Check.format(r)
      end

      # a cut before the server has the request: it did not take it
      r =
        calls("far_cut", :answers,
          nodes: [left: [:alice, :eve], right: [:server]],
          clients: [
            alice: {@fix, :ask, [{:pid, :server}]},
            eve: {@fix, :cut, [{:pid, :server}]}
          ],
          keep_alive: [:alice, :eve],
          leads_to: Laws.answered(server: [:alice])
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end

    test "no call at all, and names that are none of the scenario's" do
      r = calls("none", :answers, clients: [alice: {@fix, :idle, []}, bob: {@fix, :idle, []}])
      assert r.kind == :not_covered, Check.format(r)

      for bad <- [[], [server: []], [:server], :server] do
        assert_raise ArgumentError, ~r/answered\/1 takes the callers/, fn ->
          Laws.answered(bad)
        end
      end

      assert_raise ArgumentError, ~r/Laws.answered: :carol is not a process/, fn ->
        calls("names", :answers, leads_to: Laws.answered(server: [:carol]))
      end
    end
  end
end
