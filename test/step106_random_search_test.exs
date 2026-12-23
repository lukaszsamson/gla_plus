defmodule GlaPlus.Step106RandomSearchTest do
  @moduledoc """
  Step 106: `search: {:random, runs: N, depth: D, seed: S}`, TLC's
  simulation mode. A violation it finds is a counterexample like any
  other; finding none is `:no_violation_found`, never a pass; what needs
  every run is refused.
  """
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias GlaPlus.{Check, Laws, Scenario}

  @moduletag :tlc
  @moduletag timeout: 300_000

  @lost "examples/counter/lost_update.exs"
  @fixed "scenarios/two_increments_fixed.exs"

  defp random(path, search, extra \\ %{}) do
    path |> Scenario.load() |> Map.merge(extra) |> Map.put(:search, {:random, search})
  end

  describe "a violation found at random" do
    test "is the known counterexample, with a trace that is rendered and replays" do
      r = Check.run(random(@lost, runs: 50, depth: 30, seed: 1))

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "NoLostIncrement"
      assert r.search == {:random, [runs: 50, depth: 30, seed: 1]}
      # (no second, exhaustive run for the terminal observations)
      assert r.terminals == nil
      assert r.stats.checked > 0 and r.stats.seed == 1

      text = Check.format(r)
      assert text =~ "COUNTEREXAMPLE  NoLostIncrement"

      assert text =~
               "found by a random search (TLC simulation mode, 50 runs of depth ≤ 30, seed 1)"

      assert text =~ "calls counter with {:write, 1}"
      # the steps are numbered without gaps (a stuttering step is dropped
      # and the rest numbered again); state 1 is the initial one
      assert Enum.map(r.trace, & &1.n) == Enum.to_list(2..(length(r.trace) + 1))

      script = GlaPlus.Replay.script(r, Scenario.load(@lost))
      path = Path.join(r.dir, "replay.exs")
      File.write!(path, script)
      {out, _} = System.cmd("elixir", [path], stderr_to_stdout: true)
      assert out =~ "REPRODUCED" and not (out =~ "NOT REPRODUCED"), out
    end

    @tag :full
    test "the same seed makes the same runs" do
      a = Check.run(random(@lost, runs: 50, depth: 30, seed: 4))
      b = Check.run(random(@lost, runs: 50, depth: 30, seed: 4))

      assert a.kind == :counterexample and b.kind == :counterexample
      assert a.trace == b.trace and a.property == b.property
      # (not the count of states checked: TLC's worker goes on while the
      # trace is printed, and how far it gets differs)
    end

    @tag :full
    test "a deadlock is reported as one" do
      r =
        Check.run(%{
          name: "random_stuck",
          files: ["test/fixtures/receive.ex"],
          servers: [echo: {Fix.Echo, nil}],
          clients: [c1: {Fix.Receiver, :stuck, []}],
          bounds: %{max_mailbox: 5, min_int: 0, max_int: 200, max_timer_fires: 1},
          props: "scenarios/results_props.tla",
          observe: true,
          allow_crash: true,
          search: {:random, runs: 20, depth: 40, seed: 7}
        })

      assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
    end

    @tag :full
    test "a bound that is exceeded is inconclusive, as in an exhaustive search" do
      r =
        Check.run(%{
          name: "random_overflow",
          files: ["test/fixtures/review.ex"],
          clients: [c1: {Fix.Review, :guard_overflow, [2]}],
          bounds: %{max_mailbox: 2, min_int: 0, max_int: 2},
          props: "scenarios/results_props.tla",
          allow_crash: true,
          observe: true,
          search: {:random, runs: 20, depth: 40, seed: 7}
        })

      assert r.kind == :inconclusive, Check.format(r)
      assert r.reason =~ "integer bound exceeded inside a guard"
    end

    test "code that is not translated is unsupported, as in an exhaustive search" do
      r =
        Check.run(%{
          name: "random_unsupported",
          files: ["test/fixtures/stubs.ex"],
          clients: [c1: {Fix.Clocked, :stamp, [:a]}],
          bounds: %{max_mailbox: 1, min_int: 0, max_int: 99},
          props: "scenarios/results_props.tla",
          observe: true,
          search: {:random, runs: 20, depth: 40, seed: 7}
        })

      assert r.kind == :unsupported and r.reason =~ "System.system_time/1", Check.format(r)
    end
  end

  describe "no violation found" do
    test "is its own kind, never a pass" do
      r = Check.run(random(@fixed, runs: 30, depth: 30, seed: 1))

      assert r.kind == :no_violation_found, Check.format(r)
      refute r.kind == :pass
      refute r.exhaustive
      assert r.stats.runs == 30 and r.stats.depth == 30 and r.stats.seed == 1
      assert r.stats.checked > 0

      text = Check.format(r)

      assert text =~
               "NO VIOLATION FOUND in 30 random runs of depth ≤ 30 (seed 1): not a pass"

      refute text =~ "PASS"
      assert text =~ "terminal observations are not collected"

      manifest = r.dir |> Path.join("manifest.json") |> File.read!() |> :json.decode()
      assert manifest["result"] == "no_violation_found"
      assert manifest["exhaustive"] == false
      assert manifest["search"] == %{"runs" => 30, "depth" => 30, "seed" => 1}
    end

    @tag :full
    test "the same seed makes the same runs" do
      a = Check.run(random(@fixed, runs: 30, depth: 30, seed: 9))
      b = Check.run(random(@fixed, runs: 30, depth: 30, seed: 9))
      assert a.kind == :no_violation_found and b.kind == :no_violation_found
      assert a.stats.checked == b.stats.checked
    end

    @tag :full
    test "is vacuous (inconclusive) when no run reaches a successful end" do
      r = Check.run(random(@fixed, runs: 20, depth: 3, seed: 1))
      assert r.kind == :inconclusive, Check.format(r)
      assert r.reason =~ "vacuous: none of the 20 random runs of at most 3 steps"
    end

    @tag :full
    test "a seed is chosen when none is given, and said" do
      r = Check.run(random(@fixed, runs: 5, depth: 30))
      assert {:random, opts} = r.search
      assert is_integer(opts[:seed])
      assert Check.format(r) =~ "(seed #{opts[:seed]})"
    end

    @tag :full
    test "GlaPlus.Laws.check!/2 does not take it, even with exhaustive: false" do
      scenario = @fixed |> Scenario.load() |> Map.from_struct()
      scenario = %{scenario | search: {:random, runs: 20, depth: 30, seed: 1}}

      for opts <- [[], [exhaustive: false]] do
        e = assert_raise Laws.Error, fn -> Laws.check!([scenario], opts) end
        assert e.message =~ "NO VIOLATION FOUND"
        assert [{_, %{kind: :no_violation_found}}] = e.results
      end
    end

    @tag :full
    test "mix gla.check --random exits with 2" do
      Mix.shell(Mix.Shell.IO)

      out =
        capture_io(fn ->
          status =
            try do
              Mix.Tasks.Gla.Check.run([@fixed, "--random", "20", "--depth", "30", "--seed", "1"])
              0
            catch
              :exit, {:shutdown, n} -> n
            end

          send(self(), {:status, status})
        end)

      assert_received {:status, 2}
      assert out =~ "NO VIOLATION FOUND in 20 random runs of depth ≤ 30 (seed 1)"
    end
  end

  describe "refused" do
    defp base,
      do: %{name: "random_refused", clients: [c1: {Fix.Clocked, :stamp, [:a]}]}

    defp refused(extra, message) do
      e =
        assert_raise ArgumentError, fn ->
          Scenario.new(Map.merge(base(), extra))
        end

      assert e.message =~ message
    end

    test "what needs every run" do
      rnd = {:random, runs: 10, depth: 10, seed: 1}
      refused(%{search: rnd, checks: [:one_outcome]}, "checks: [:one_outcome]")
      refused(%{search: rnd, properties: ["Live"]}, "properties: (temporal formulas)")

      refused(
        %{search: rnd, refines: [{"x.tla", variables: %{n: {Fix.Clocked, :stamp}}}]},
        "refines:"
      )
    end

    test "a search: of another shape" do
      refused(%{search: :random}, "search: is :exhaustive or {:random")
      refused(%{search: {:random, runs: 0}}, "runs: is a positive integer")
      refused(%{search: {:random, depth: :deep}}, "depth: is a positive integer")
      refused(%{search: {:random, seed: -1}}, "seed: is a non-negative integer")
      refused(%{search: {:random, tries: 3}}, "takes runs:, depth: and seed:")
    end

    test "a scenario built as a struct is checked when it is run" do
      s = %{Scenario.new(base()) | search: {:random, runs: 1}, checks: [:one_outcome]}
      assert_raise ArgumentError, ~r/one_outcome/, fn -> Check.run(s) end
    end

    test "defaults: 1000 runs of depth 100" do
      s = Scenario.new(Map.put(base(), :search, {:random, []}))
      assert s.search == {:random, [runs: 1000, depth: 100, seed: nil]}
      assert Scenario.new(base()).search == :exhaustive
    end
  end
end
