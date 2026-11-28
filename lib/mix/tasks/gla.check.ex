defmodule Mix.Tasks.Gla.Check do
  @shortdoc "Model checks a GLA+ scenario with TLC"
  @moduledoc """
      mix gla.check SCENARIO.exs [SCENARIO.exs ...] [options]

  Compiles the scenario's modules to TLA+, runs TLC and prints the result
  of each scenario: a pass, a counterexample with its trace, `unsupported`
  or `inconclusive`. See the guide "What a result means".

  ## Options

    * `--replay` - for a counterexample, also write `replay.exs` into the
      run directory: a script that runs the processes on the BEAM in the
      order of the trace and prints what each ended with. (Not for
      scenarios with stubs. Without an expectation the script reports and
      gives no verdict; see `GlaPlus.Replay`.)
    * `--exhaustive` - for continuous integration: a pass counts only if
      every state within the bounds was explored. A pass that says "not
      exhaustive" (a timer that was never allowed to fire, a call
      timeout outside its budget) is reported and exits with 2.
    * `--timeout SECONDS` - the time TLC may take, per run
    * `--workers N` - TLC worker threads (`auto` for one per core)

  ## Exit status

    * 0 - every scenario passed
    * 1 - a counterexample was found
    * 2 - no counterexample, but a scenario was unsupported or inconclusive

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
        strict: [replay: :boolean, timeout: :integer, workers: :string, exhaustive: :boolean]
      )

    if invalid != [] or paths == [] do
      Mix.raise(
        "usage: mix gla.check SCENARIO.exs [...] [--replay] [--exhaustive] [--timeout S] [--workers N]"
      )
    end

    Mix.Task.run("compile")

    kinds =
      for path <- paths do
        scenario = GlaPlus.Scenario.load(path)

        scenario =
          scenario
          |> then(&if(opts[:timeout], do: %{&1 | timeout: opts[:timeout]}, else: &1))
          |> then(&if(opts[:workers], do: %{&1 | workers: workers(opts[:workers])}, else: &1))

        result = GlaPlus.Check.run(scenario)
        Mix.shell().info("== #{path}\n" <> GlaPlus.Check.format(result) <> "\n")
        if opts[:replay], do: replay(result, scenario)

        if result.kind == :pass and opts[:exhaustive] == true and result.exhaustive != true do
          Mix.shell().info("--exhaustive: this pass is not exhaustive and does not count\n")
          :inconclusive
        else
          result.kind
        end
      end

    cond do
      Enum.all?(kinds, &(&1 == :pass)) -> :ok
      :counterexample in kinds -> exit({:shutdown, 1})
      true -> exit({:shutdown, 2})
    end
  end

  defp workers("auto"), do: "auto"
  defp workers(n), do: String.to_integer(n)

  defp replay(%{kind: :counterexample, dir: dir} = result, scenario) do
    path = Path.join(dir, "replay.exs")
    File.write!(path, GlaPlus.Replay.script(result, scenario))

    Mix.shell().info(
      "replay: elixir #{Path.relative_to_cwd(path)}   (add -pa EBIN for libraries that are not compiled by the scenario's files)\n"
    )
  rescue
    e in ArgumentError -> Mix.shell().info("replay: not written (#{Exception.message(e)})\n")
  end

  defp replay(_result, _scenario), do: :ok
end
