defmodule GlaPlus.Step1CounterTest do
  @moduledoc """
  Step 1 gate: the models GENERATED from the fixtures behave like the
  hand-written ones, and the compiler notices when the code changes.
  """
  use ExUnit.Case, async: false
  import GlaPlus.ModelCase
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag timeout: 600_000

  @buggy "test/fixtures/counter.ex"
  @fixed "test/fixtures/counter_fixed.ex"

  test "buggy counter: counterexample with the stale read and the write in the trace" do
    r = Check.run(GlaPlus.Scenario.load("scenarios/two_increments.exs"))
    assert r.kind == :counterexample
    assert r.property == "NoLostIncrement"
    assert terminals(r) == ["1", "2"]

    text = Check.format(r)
    assert text =~ "calls srv with :read    (test/fixtures/counter.ex:13)"
    assert text =~ "calls srv with {:write, 1}    (test/fixtures/counter.ex:14)"
    # both clients read 0 before either write is handled
    reads = Enum.filter(r.trace, &(&1.text =~ "returns {:reply, 0, 0}"))
    first_write = Enum.find(r.trace, &(&1.text =~ "handle_call({:write"))
    assert length(reads) == 2 and Enum.all?(reads, &(&1.n < first_write.n))
  end

  test "repaired counter: pass, terminal value exactly 2, same state count as the hand model" do
    r = Check.run(GlaPlus.Scenario.load("scenarios/two_increments_fixed.exs"))
    assert r.kind == :pass
    assert terminals(r) == ["2"]
    assert r.stats.distinct == 22
  end

  @tag :full
  test "manifest records inputs, bounds, assumptions and toolchain" do
    r = Check.run(GlaPlus.Scenario.load("scenarios/two_increments_fixed.exs"))
    manifest = r.dir |> Path.join("manifest.json") |> File.read!() |> :json.decode()
    assert manifest["result"] == "pass"
    assert manifest["bounds"]["max_int"] == 2
    assert is_binary(manifest["inputs"]["test/fixtures/counter_fixed.ex"])
    assert manifest["toolchain"]["otp"] == System.otp_release()
    assert Enum.any?(manifest["assumptions"], &(&1 =~ "a message is in it when it is sent"))
    assert Enum.any?(manifest["assumptions"], &(&1 =~ "timeouts are not modelled"))
  end

  describe "mutations of the repaired counter" do
    @tag :full
    test "a wrong reply with the right count is caught by the property" do
      file = mutate(@fixed, "MutReply", [{"{:reply, :ok, n + 1}", "{:reply, :error, n + 1}"}])

      r =
        Check.run(
          counter("mut_reply", file, MutReply.CounterFixed, MutReply.CounterFixedClient, 2)
        )

      assert r.kind == :counterexample and r.property == "NoLostIncrement"
      # the count alone would not have shown it
      assert terminals(r) == ["2"]
    end

    @tag :full
    test "wrong arithmetic does not pass" do
      file = mutate(@fixed, "MutArith", [{"n + 1}", "n + 2}"}])

      r =
        Check.run(
          counter("mut_arith", file, MutArith.CounterFixed, MutArith.CounterFixedClient, 2)
        )

      # 0 + 2 + 2 leaves the declared integer range before both clients finish
      assert r.kind == :inconclusive
      assert r.reason =~ "integer bound exceeded"

      wide =
        counter("mut_arith_wide", file, MutArith.CounterFixed, MutArith.CounterFixedClient, 2, %{
          bounds: %{max_mailbox: 2, min_int: 0, max_int: 4}
        })

      r = Check.run(wide)
      assert r.kind == :counterexample and terminals(r) == ["4"]
    end

    @tag :full
    test "a changed return shape is a crash, found without any user property" do
      file = mutate(@fixed, "MutShape", [{"{:reply, :ok, n + 1}", "{:replied, :ok, n + 1}"}])

      scenario =
        counter("mut_shape", file, MutShape.CounterFixed, MutShape.CounterFixedClient, 2, %{
          invariants: []
        })

      r = Check.run(scenario)
      assert r.kind == :counterexample and r.property == "NoCrash"
      assert Check.format(r) =~ "EXITS with {:bad_return_value, {:replied, :ok, 1}}"
    end

    @tag :full
    test "an unknown side effect is reported as unsupported, with its line" do
      file =
        mutate(@fixed, "MutEffect", [
          {"def handle_call(:inc, _from, n), do: {:reply, :ok, n + 1}",
           "def handle_call(:inc, _from, n) do\n    IO.puts(\"x\")\n    {:reply, :ok, n + 1}\n  end"}
        ])

      r =
        Check.run(
          counter("mut_effect", file, MutEffect.CounterFixed, MutEffect.CounterFixedClient, 2)
        )

      assert r.kind == :unsupported
      assert r.reason =~ "call to IO.puts/1"
      assert r.reason =~ "MutEffect.ex:7"
      assert r.reason =~ "MutEffect.CounterFixed.handle_call/3"
    end

    @tag :full
    test "a request with no clause crashes the server" do
      file =
        mutate(@fixed, "MutClause", [
          {"GenServer.call(pid, :inc, :infinity)", "GenServer.call(pid, :increment, :infinity)"}
        ])

      r =
        Check.run(
          counter("mut_clause", file, MutClause.CounterFixed, MutClause.CounterFixedClient, 1)
        )

      assert r.kind == :counterexample and r.property == "NoCrash"

      assert Check.format(r) =~
               "handle_call(:increment) from c1, EXITS with {:function_clause, []}"
    end
  end

  test "an integer bound that is too small is inconclusive, never a pass" do
    scenario =
      counter("small_int", @fixed, Fix.CounterFixed, Fix.CounterFixedClient, 2, %{
        bounds: %{max_mailbox: 2, min_int: 0, max_int: 1}
      })

    r = Check.run(scenario)
    assert r.kind == :inconclusive and r.reason =~ "integer bound exceeded at srv"
  end

  @tag :full
  test "a mailbox bound that is too small is inconclusive, never a pass" do
    scenario =
      counter("small_mbox", @fixed, Fix.CounterFixed, Fix.CounterFixedClient, 2, %{
        bounds: %{max_mailbox: 1, min_int: 0, max_int: 2}
      })

    r = Check.run(scenario)
    assert r.kind == :inconclusive and r.reason =~ "mailbox bound exceeded at srv"
  end

  describe "refinement of an independently written abstract counter (HLD 7g)" do
    defp refine(name, file, server, client, extra \\ %{}) do
      counter(
        name,
        file,
        server,
        client,
        2,
        Map.merge(
          %{props: "scenarios/counter_refines.tla", properties: ["RefinesAbstractCounter"]},
          extra
        )
      )
    end

    @tag :full
    test "the repaired counter refines it" do
      r = Check.run(refine("refine_fixed", @fixed, Fix.CounterFixed, Fix.CounterFixedClient))
      assert r.kind == :pass
    end

    @tag :full
    test "wrong arithmetic breaks refinement" do
      file = mutate(@fixed, "RefArith", [{"n + 1}", "n + 2}"}])
      wide = %{bounds: %{max_mailbox: 2, min_int: 0, max_int: 4}, invariants: []}

      r =
        Check.run(
          refine("refine_arith", file, RefArith.CounterFixed, RefArith.CounterFixedClient, wide)
        )

      assert r.kind == :counterexample and r.property =~ "RefinesAbstractCounter"
    end

    @tag :full
    test "a wrong reply still refines the abstract counter; only the reply property sees it" do
      file = mutate(@fixed, "RefReply", [{"{:reply, :ok, n + 1}", "{:reply, :error, n + 1}"}])

      r =
        Check.run(
          refine("refine_reply", file, RefReply.CounterFixed, RefReply.CounterFixedClient, %{
            invariants: []
          })
        )

      assert r.kind == :pass

      r =
        Check.run(
          refine("refine_reply2", file, RefReply.CounterFixed, RefReply.CounterFixedClient)
        )

      assert r.kind == :counterexample and r.property == "NoLostIncrement"
    end
  end

  @tag :full
  test "scaling: 1 to 4 clients, expected terminal sets" do
    rows =
      for n <- 1..4 do
        {t_bug, bug} =
          :timer.tc(fn ->
            Check.run(
              counter("scale_buggy_#{n}", @buggy, Fix.Counter, Fix.CounterClient, n, %{
                invariants: []
              })
            )
          end)

        {t_fix, fix} =
          :timer.tc(fn ->
            Check.run(
              counter("scale_fixed_#{n}", @fixed, Fix.CounterFixed, Fix.CounterFixedClient, n)
            )
          end)

        # without the property the buggy model is explored completely
        assert bug.kind == :pass
        assert terminals(bug) == Enum.map(1..n, &to_string/1)
        assert fix.kind == :pass
        assert terminals(fix) == [to_string(n)]
        {n, bug.stats.distinct, div(t_bug, 1000), fix.stats.distinct, div(t_fix, 1000)}
      end

    File.mkdir_p!("_gla")

    File.write!(
      "_gla/scaling.txt",
      "clients buggy_distinct buggy_ms fixed_distinct fixed_ms\n" <>
        Enum.map_join(rows, "\n", fn row -> row |> Tuple.to_list() |> Enum.join(" ") end) <> "\n"
    )
  end
end
