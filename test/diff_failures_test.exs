defmodule GlaPlus.DiffFailuresTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Diff, Scenario}

  @moduletag :tmp_dir
  @moduletag :tlc
  @moduletag :full
  @moduletag timeout: 120_000

  defmodule Interrupted do
    def targets, do: ["first", "second"]
    def probes("first"), do: [Enum.at(Diff.Options.probes(":counters.new"), 3)]
    def probes("second"), do: raise("cannot prepare the next target")
    def helpers(_), do: Diff.Options.helpers(":counters.new")
  end

  test "a later error preserves a reported difference" do
    check =
      ~S|Len(g2[2].l) # 1 \/ g2[2].l[i] \notin {TAtom("write_concurrency"), TAtom("atomics")}|

    change = {String.replace(check, "# 1", "< 1"), check}

    GlaPlus.Fuzz.Race.with_kernel(change, fn ->
      report = fn _, _, _, result -> send(self(), result) end

      assert {:interrupted_sweep, reason} =
               catch_throw(Diff.Probes.run(Interrupted, "all", nil, 5000, report))

      assert reason =~ "cannot prepare the next target"
      assert_received {:different, {:error, :badarg}, [0]}
    end)
  end

  test "a deterministic probe returns on the BEAM where the model fails", %{tmp_dir: dir} do
    file = Path.join(dir, "failure.ex")

    for {body, property} <- [
          {"exit(:crash)", "NoCrash"},
          {"receive do :never -> :ok end", "Deadlock"}
        ] do
      File.write!(file, """
      defmodule Fix.FailingProbe do
        def run, do: (#{body})
        def probe(1), do: :returned
      end
      """)

      s =
        Scenario.new(%{
          name: "failure_probe",
          files: [file],
          clients: [client: {Fix.FailingProbe, :run, []}]
        })

      assert {:ok, [{:different, :returned, {:counterexample, ^property}}]} =
               Diff.run_cases(s, [1], 5000)
    end
  end
end
