defmodule GlaPlus.Step114RandomSpeedTest do
  @moduledoc """
  Step 114: a random search takes Next apart into actions (`GlaSimNext`,
  one for each process and each kind of step of the system) and ends a
  run where only the stutter is left (`GlaSimGoOn`, a constraint). What
  this must not change: the steps there are, a law of the end state, a
  deadlock, "no violation found" for code that passes. See
  docs/STEP41.md, "Step 114".
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RunDir}
  alias Fix.Laws.{Client, Counter, Props}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000

  @kernel Path.join(RunDir.priv(), "tla/GlaKernel.tla")

  defp counter(name, fun, search, opts \\ []) do
    Check.run(
      Map.merge(
        %{
          name: "step114_#{name}",
          files: ["test/fixtures/laws.ex"],
          servers: [counter: {Counter, 0}],
          clients: [
            alice: {Client, fun, [{:pid, :counter}]},
            bob: {Client, fun, [{:pid, :counter}]}
          ],
          bounds: %{max_int: 3},
          search: if(search, do: {:random, search}, else: :exhaustive)
        },
        Map.new(opts)
      )
    )
  end

  # the names of the actions in a block of the kernel's text, in order
  defp actions(text),
    do: Regex.scan(~r/\b([A-Z]\w*)\((?:p|d|m|t|e|w|q)\)/, text) |> Enum.map(&Enum.at(&1, 1))

  defp block(text, from, to) do
    [_, rest] = String.split(text, from, parts: 2)
    [body | _] = String.split(rest, to, parts: 2)
    body
  end

  test "GlaSimNext has the steps of GlaAllSteps, and those of Next around it" do
    text = File.read!(@kernel)
    all = block(text, "\nGlaAllSteps(gla_any) ==", "\nKernelStep(gla_any) ==")

    # The full search scans for pending exits once. Simulation tries
    # one process at a time with the same guard.
    sim = block(text, "\nGlaSimNext(gla_any) ==", "\nGlaSimGoOn ==")

    assert all =~
             ~S|\E gla_clear \in {NoPendingExits} : \E p \in Procs : GlaProcessStep(p, gla_clear)|

    assert sim =~ "Via2(GlaProcessStep, p, NoPendingExits)"
    all = String.replace(all, "GlaProcessStep(p, gla_clear)", "GlaProcessStep(p)")
    sim = String.replace(sim, "Via2(GlaProcessStep, p, NoPendingExits)", "GlaProcessStep(p)")

    names = fn body ->
      Regex.scan(
        ~r/\b(ConnectPending|GnPartition|GnExchange|GnResolved|Tick|TimerStall|CallStall|Stutter)\b/,
        body
      )
      |> Enum.map(&Enum.at(&1, 1))
    end

    assert actions(all) ++ ["PgDeliver", "PgSecond"] == actions(sim)
    assert names.(all) == names.(sim)
    # (the overflow of pg's mailboxes, as Next has it)
    assert sim =~ ~s{Halt(<<"overflow", "mailbox", q>>}
  end

  @tag :full
  test "a random search runs TLC with GlaSimNext and the constraint" do
    r = counter("cfg", :increment_atomically, runs: 2, depth: 40, seed: 1)
    cfg = File.read!(Path.join(r.dir, "MC.cfg"))
    assert cfg =~ "NEXT GlaSimSearch" and cfg =~ "CONSTRAINT GlaSimGoOn"

    e = counter("cfg_exhaustive", :increment_atomically, nil) |> Map.get(:dir)
    refute File.read!(Path.join(e, "MC.cfg")) =~ "GlaSim"
  end

  describe "with the run ended at its end" do
    @tag :full
    test "a law of the end state is found, with a trace that is formatted" do
      for seed <- 1..3 do
        r =
          counter("finally_lost", :increment, [runs: 50, depth: 300, seed: seed],
            finally: [{Props, :no_lost}]
          )

        assert r.kind == :counterexample, Check.format(r)
        assert r.property == "Fix.Laws.Props.no_lost/1"
        assert Check.format(r) =~ "a run that has ended"
        assert Enum.map(r.trace, & &1.n) == Enum.to_list(2..(length(r.trace) + 1))
      end
    end

    @tag :full
    test "code that passes is no violation found, never a pass, and the runs end early" do
      for seed <- 1..3 do
        r =
          counter("finally_ok", :increment_atomically, [runs: 30, depth: 300, seed: seed],
            finally: [{Props, :no_lost}]
          )

        assert r.kind == :no_violation_found, Check.format(r)
        refute r.exhaustive
        # 30 runs that stuttered to 300 would check 9 000 states or more
        assert r.stats.checked < 30 * 300 / 4, inspect(r.stats)
      end
    end

    test "a deadlock is still reported as one" do
      r =
        Check.run(%{
          name: "step114_stuck",
          files: ["test/fixtures/receive.ex"],
          servers: [echo: {Fix.Echo, nil}],
          clients: [c1: {Fix.Receiver, :stuck, []}],
          bounds: %{max_mailbox: 5, min_int: 0, max_int: 200, max_timer_fires: 1},
          props: "scenarios/results_props.tla",
          observe: true,
          allow_crash: true,
          search: {:random, runs: 20, depth: 400, seed: 7}
        })

      assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
    end
  end
end
