defmodule GlaPlus.Step184GlobalStuckAndErasedTest do
  @moduledoc """
  What a check of three nodes that share the names of `:global` leaves out
  where the code does not use `:global`: docs/STEP41.md, step 184.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check
  import GlaPlus.ReplayRuns, only: [timeout: 1]

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: timeout(240_000)
  @fix Fix.GlobalSessions

  defp scenario(name, a, b, opts) do
    Map.merge(
      %{
        name: "global_sessions_" <> name,
        files: ["test/fixtures/global_sessions.ex"],
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        clients: [
          alice: {@fix, a, [{:pid, :bob}, {:pid, :carol}]},
          bob: {@fix, b, [{:pid, :alice}, {:pid, :carol}]},
          carol: {@fix, :idle, [{:pid, :alice}, {:pid, :bob}]}
        ],
        connect_all: true,
        keep_alive: [:alice, :bob, :carol],
        clock: :quiet,
        bounds: %{max_int: 8001, max_timer_fires: 5},
        checks: []
      },
      Map.new(opts)
    )
  end

  describe "a program that does not use :global" do
    test "the result says what is left out after a cut" do
      says = fn r -> Enum.any?(r.assumptions, &(&1 =~ "no use of :global")) end
      s = scenario("no_global_cut", :only_cuts, :idle, [])
      r = Check.run(s)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert says.(r), inspect(r.assumptions)
      # (the model of a program that can use it leaves nothing out)
      refute says.(Check.run(scenario("control_global", :lets_it_join, :idle, [])))
    end
  end
end
