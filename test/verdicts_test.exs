defmodule GlaPlus.VerdictsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag timeout: 600_000

  test "a long error from TLC can still be written to the manifest" do
    raw = "Error: " <> String.duplicate("é", 700)
    assert {:error, message} = GlaPlus.TLC.Output.outcome(raw)
    assert String.valid?(message)
    assert String.length(message) <= 607
    assert :json.decode(IO.iodata_to_binary(:json.encode(message))) == message
  end

  defp run(name, fun, opts) do
    Check.run(
      Map.merge(
        %{
          name: "verdict_" <> name,
          files: ["test/fixtures/verdicts.ex"],
          clients: [alice: {Fix.Verdicts, fun, []}]
        },
        Map.new(opts)
      )
    )
  end

  defp refute_exhaustive(result) do
    refute result.exhaustive
    manifest = File.read!(Path.join(result.dir, "manifest.json")) |> :json.decode()
    assert manifest["exhaustive"] == false
    assert manifest["limits"] == result.limits
  end

  describe "verdicts" do
    @describetag :tlc

    test "skipping generic checks cannot hide a second outcome" do
      r = run("ends", :choose, checks: [:one_outcome], skip_generic: ["GlaTerminalProbe"])
      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
      assert Enum.sort(r.terminals) == [%{alice: {:ok, :a}}, %{alice: {:ok, :b}}]
    end

    test "skipping generic checks cannot hide unsupported code on one branch" do
      r = run("halt", :maybe_unsupported, skip_generic: ["GlaNoHalt"])
      assert r.kind == :unsupported, Check.format(r)
    end

    test "skipping generic checks cannot hide a timer cut" do
      r =
        run("cut", :timer,
          keep_alive: [:alice],
          bounds: %{max_timer_fires: 0},
          skip_generic: ["GlaTimerProbe"]
        )

      assert r.kind == :pass, Check.format(r)
      refute_exhaustive(r)
      assert Enum.any?(r.limits, &(&1 =~ "max_timer_fires: 0"))
    end

    test "a counterexample reports limits of the follow-up search for observations" do
      r =
        run("follow", :timer,
          keep_alive: [:alice],
          bounds: %{max_timer_fires: 0},
          finally: [{Fix.Verdicts, :no}],
          checks: [:one_outcome]
        )

      assert r.kind == :counterexample, Check.format(r)
      assert [%{alice: {:ok, :ok}}] = r.terminals
      assert Enum.any?(r.limits, &(&1 =~ "max_timer_fires: 0"))
      assert Check.format(r) =~ "max_timer_fires: 0"
      refute_exhaustive(r)
    end

    test "exceeding a bound leaves the search incomplete" do
      r = run("overflow", :overflow, bounds: %{max_mailbox: 1})
      assert r.kind == :inconclusive and r.reason =~ "mailbox", Check.format(r)
      refute_exhaustive(r)
    end

    test "a TLC timeout leaves the search incomplete" do
      r = run("timeout", :choose, timeout: 0)
      assert r.kind == :inconclusive and r.reason =~ "TLC did not finish", Check.format(r)
      refute_exhaustive(r)
    end

    test "a random counterexample does not make the search exhaustive" do
      r =
        run("random", :choose,
          finally: [{Fix.Verdicts, :no}],
          search: {:random, runs: 5, depth: 20, seed: 1}
        )

      assert r.kind == :counterexample, Check.format(r)
      refute_exhaustive(r)
    end

    test "one_outcome builds its witness from the completed liveness search" do
      Application.put_env(:gla_plus, :liveness_states, 2)
      on_exit(fn -> Application.delete_env(:gla_plus, :liveness_states) end)

      r = run("live", :choose, checks: [:one_outcome], eventually: [{Fix.Verdicts, :yes}])
      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
      assert Enum.sort(r.terminals) == [%{alice: {:ok, :a}}, %{alice: {:ok, :b}}]
      assert r.trace != []
      assert File.read!(Path.join(r.dir, "live.out")) =~ "GLA_TERMINAL"
      refute File.read!(Path.join(r.dir, "MC.out")) =~ "GLA_TERMINAL"
    end
  end
end
