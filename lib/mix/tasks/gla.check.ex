defmodule Mix.Tasks.Gla.Check do
  @shortdoc "Model checks a GLA+ scenario with TLC"
  @moduledoc """
      mix gla.check SCENARIO.exs [SCENARIO.exs ...] [options]

  Compiles the scenario's modules to TLA+, runs TLC and prints the result
  of each scenario: a pass, a counterexample with its trace, `unsupported`,
  `inconclusive`, `no violation found` or `not covered`. See the guide "What a result means".

  ## Options

    * `--explain` - suggest what to check next for common bounds,
      incomplete searches and missing coverage. Does not rerun TLC.
    * `--export-test PATH_test.exs` - for a counterexample, write an ExUnit
      test that loads this scenario and requires an exhaustive pass.
      Takes one scenario. Never overwrites a file.
    * `--cache` - reuse TLC output for an identical exhaustive pass. Off by default.
      Translation still runs. See the guide "What a result means" for limits.
    * `--diagnose` - show recorded dependencies and ask TLC to compare
      call or arrival orders. With `--diagnose-html` also write
      `diagnosis.html` beside the trace. See `GlaPlus.Diagnosis` for limits.
    * `--replay` - for a counterexample, also write `replay.exs` into the
      run directory: a script that runs the processes on the BEAM in the
      order of the trace and prints what each ended with. (On one node
      stubs are refused. Without an expectation the script reports and
      gives no verdict. With `nodes:` it starts real nodes, is not
      written for a trace it could not follow, and says `REPRODUCED` only
      for a property that it asks of the nodes, with ` WITH DELAYED MESSAGES`
      if it had to keep messages back; see `GlaPlus.Replay`.)
    * `--exhaustive` - for continuous integration: a pass counts only if
      every state within the bounds was explored. A pass that says "not
      exhaustive" (a timer that was never allowed to fire, a call
      timeout outside its budget) is reported and exits with 2.
    * `--timeout SECONDS` - the time TLC may take, per run
    * `--workers N` - TLC worker threads (`auto` for one per core)
    * `--shorter` - for a random counterexample, spend up to 15 more seconds
      looking for a shorter execution violating the same property. The cause
      can differ. The original trace is kept for replay and diagnosis.
    * `--random RUNS` - search at random instead of exhaustively: RUNS
      runs of TLC's simulation mode (the scenario's `search:` becomes
      `{:random, runs: RUNS, ...}`); with `--depth D` (steps per run,
      default 100) and `--seed S` (default: one is chosen and printed).
      Finding nothing is "NO VIOLATION FOUND", which is not a pass.

  ## Exit status

    * 0 - every scenario passed
    * 1 - a counterexample was found
    * 2 - no counterexample, but a scenario was unsupported or inconclusive,
      or a random search (`--random`, or `search: {:random, ...}` in the
      scenario) found no violation, or an entry of `cover:` or
      `cover_finally:` was reached by no run (`NOT COVERED`): none of
      these is a pass, so it does not exit with 0
    * 3 - a check could not be run: wrong options, a project that does not
      compile, a scenario file that is missing or that is no valid
      scenario, or any other error (the message is printed). The
      scenarios after it are not checked. If one before it had a
      counterexample the status is 1

  A pass with `floats: :fractions`, or one that says "not exhaustive",
  is a pass for what the result line says and exits with 0, unless
  `--exhaustive` is given.

  Every run also writes `manifest.json` into its directory under
  `_gla/runs`: the result, whether it was exhaustive, the bounds, the
  assumptions the model made, digests of the inputs and the toolchain.
  """
  use Mix.Task

  @impl true
  def run(args) do
    {opts, paths, invalid} =
      OptionParser.parse(args,
        strict: [
          cache: :boolean,
          explain: :boolean,
          export_test: :string,
          diagnose: :boolean,
          diagnose_html: :boolean,
          replay: :boolean,
          timeout: :integer,
          workers: :string,
          exhaustive: :boolean,
          shorter: :boolean,
          random: :integer,
          depth: :integer,
          seed: :integer
        ]
      )

    if invalid != [] or paths == [] or
         ((opts[:depth] || opts[:seed]) && !opts[:random]) do
      cannot_run(
        "usage: mix gla.check SCENARIO.exs [...] [--cache] [--explain] [--export-test PATH_test.exs] [--diagnose | --diagnose-html] [--replay] [--exhaustive] [--timeout S] [--workers N] [--shorter] [--random RUNS [--depth D] [--seed S]]",
        []
      )
    end

    if opts[:timeout] && opts[:timeout] <= 0,
      do: cannot_run("--timeout must be a positive integer", [])

    if file = opts[:export_test] do
      unless length(paths) == 1 and String.ends_with?(file, "_test.exs"),
        do: cannot_run("--export-test needs one scenario and a path ending in _test.exs", [])
    end

    or_cannot_run([], fn -> Mix.Task.run("compile") end)

    kinds =
      Enum.reduce(paths, [], fn path, kinds ->
        [or_cannot_run(kinds, fn -> check(path, opts) end) | kinds]
      end)

    cond do
      Enum.all?(kinds, &(&1 == :pass)) -> :ok
      :counterexample in kinds -> exit({:shutdown, 1})
      true -> exit({:shutdown, 2})
    end
  end

  # Status 1 is for a counterexample, and it is what Mix, a compiler error
  # and an exception that nobody rescues end with.
  defp or_cannot_run(kinds, fun) do
    fun.()
  rescue
    e in Mix.Error -> cannot_run(Exception.message(e), kinds)
    e -> cannot_run(Exception.format(:error, e, __STACKTRACE__), kinds)
  catch
    kind, reason -> cannot_run(Exception.format(kind, reason, __STACKTRACE__), kinds)
  end

  defp cannot_run(message, kinds) do
    Mix.shell().error("mix gla.check: " <> message)
    exit({:shutdown, if(:counterexample in kinds, do: 1, else: 3)})
  end

  defp check(path, opts) do
    scenario = GlaPlus.Scenario.load(path)

    scenario =
      scenario
      |> then(&if(opts[:timeout], do: %{&1 | timeout: opts[:timeout]}, else: &1))
      |> then(&if(opts[:workers], do: %{&1 | workers: workers(opts[:workers])}, else: &1))
      |> random(opts)

    diagnose = opts[:diagnose] || opts[:diagnose_html]

    result =
      if opts[:cache] || diagnose,
        do: GlaPlus.Check.run(scenario, cache: opts[:cache], diagnose: diagnose),
        else: GlaPlus.Check.run(scenario)

    Mix.shell().info("== #{path}\n" <> GlaPlus.Check.format(result) <> "\n")

    if result.kind == :counterexample && opts[:export_test],
      do: export_test(opts[:export_test], path, result)

    if opts[:explain] do
      for hint <- GlaPlus.CheckAdvice.hints(result, scenario),
          do: Mix.shell().info("  " <> hint)
    end

    if diagnose && result.kind == :counterexample,
      do: diagnose(result, scenario, opts[:diagnose_html])

    if opts[:shorter] && result.kind == :counterexample do
      Mix.shell().info("Looking for a shorter trace (up to #{min(15, scenario.timeout)} s)")

      case GlaPlus.Shorter.run(result, scenario.timeout) do
        {:ok, alt} -> Mix.shell().info(GlaPlus.Shorter.format(result, alt))
        {:error, reason} -> Mix.shell().info("No alternative trace (#{reason})")
      end
    end

    if opts[:replay], do: replay(result, scenario)

    if result.kind == :pass and opts[:exhaustive] == true and result.exhaustive != true do
      Mix.shell().info("--exhaustive: this pass is not exhaustive and does not count\n")
      :inconclusive
    else
      result.kind
    end
  end

  defp export_test(file, path, result) do
    GlaPlus.Regression.write!(file, path, result)
    Mix.shell().info("Wrote an exhaustive regression test to #{file}")
  rescue
    e in File.Error -> Mix.shell().error("--export-test: #{Exception.message(e)}")
  end

  defp random(scenario, opts) do
    if opts[:random] do
      search =
        [runs: opts[:random], depth: opts[:depth], seed: opts[:seed]]
        |> Enum.reject(fn {_, v} -> is_nil(v) end)

      GlaPlus.Scenario.check_search!(%{scenario | search: {:random, search}})
    else
      scenario
    end
  end

  defp workers("auto"), do: "auto"

  defp workers(n) do
    case Integer.parse(n) do
      {count, ""} when count > 0 -> count
      _ -> raise ArgumentError, "--workers must be a positive integer or auto"
    end
  end

  defp diagnose(result, scenario, html?) do
    Mix.shell().info(
      "Diagnosing the trace (up to #{GlaPlus.Diagnosis.budget(scenario)} s of additional TLC search)"
    )

    {graph, comparison} = GlaPlus.Diagnosis.analyze(result, scenario)
    if graph, do: Mix.shell().info(GlaPlus.Diagnosis.Graph.format(graph))

    report =
      case comparison do
        {:ok, report} ->
          Mix.shell().info(GlaPlus.Diagnosis.format(report))
          report

        {:error, reason} ->
          Mix.shell().info("No order comparison (#{reason})")
          nil
      end

    if html? && graph do
      path = Path.join(result.dir, "diagnosis.html")

      case File.write(path, GlaPlus.Diagnosis.HTML.render(report, result, graph)) do
        :ok ->
          Mix.shell().info("Diagnosis written to #{Path.relative_to_cwd(path)}")

        {:error, reason} ->
          Mix.shell().error("Cannot write #{path} (#{:file.format_error(reason)})")
      end
    end
  end

  defp replay(%{kind: :counterexample, dir: dir} = result, scenario) do
    path = Path.join(dir, "replay.exs")
    File.write!(path, GlaPlus.Replay.script(result, scenario))

    # (_gla/runs/NAME/replay.exs while this is the latest run of the name)
    shown = Path.join(GlaPlus.RunDir.latest(dir), "replay.exs")
    Mix.shell().info("replay: elixir #{Path.relative_to_cwd(shown)}\n")
  rescue
    e in ArgumentError -> Mix.shell().info("replay: not written (#{Exception.message(e)})\n")
  end

  defp replay(_result, _scenario), do: :ok
end
