defmodule Mix.Tasks.Gla.Coverage do
  @shortdoc "Reports branches and clauses reached in a bounded exploration"
  @moduledoc """
      mix gla.coverage SCENARIO.exs [SCENARIO.exs ...] [--workers N]

      mix gla.coverage examples/counter/lost_update.exs examples/counter/repaired.exs

  Explores the scenarios in order and reports the union of translated
  alternatives. An alternative counts once and is a hit if any scenario
  reaches it. Scenarios covering the same module must use the same BEAM.

  Uses each scenario's worker count (default 1). Override it for all runs
  with `--workers N` or `--workers auto` for one thread per core.

  Explores each scenario with node steps apart. Reports
  alternatives from `files:` and `modules:` taken in a step of the model.
  The scenario's properties, observation and deadlock checks are left out
  so a counterexample does not stop the search.

  Exit status 0 means all explorations completed within their bounds.
  If any is incomplete, the command names the affected scenarios, marks
  alternatives without hits as `unknown` and exits with status 2. A command
  error gives status 3. Use `mix gla.check` for a verdict.
  """
  use Mix.Task
  alias GlaPlus.{Coverage, Scenario}

  @impl true
  def run(args) do
    if report(args).incomplete, do: exit({:shutdown, 2}), else: :ok
  end

  defp report(args) do
    {opts, paths, invalid} = OptionParser.parse(args, strict: [workers: :string])

    if paths == [] or invalid != [],
      do:
        raise(
          ArgumentError,
          "usage: mix gla.coverage SCENARIO.exs [SCENARIO.exs ...] [--workers N]"
        )

    Mix.Task.run("compile")
    Mix.shell().info("Branch coverage only. Skipping properties and observations.")
    workers = if opts[:workers], do: workers(opts[:workers])

    report =
      case paths do
        [path] ->
          Coverage.run(load(path, workers))

        paths ->
          paths
          |> Stream.map(fn path -> {path, load(path, workers)} end)
          |> Coverage.run_many()
      end

    Mix.shell().info(Coverage.format(report))
    report
  rescue
    e -> error(Exception.message(e))
  catch
    kind, reason -> error(Exception.format(kind, reason, __STACKTRACE__))
  end

  defp load(path, workers) do
    scenario = Scenario.load(path)
    %{scenario | workers: workers || scenario.workers}
  end

  defp workers("auto"), do: "auto"

  defp workers(value) do
    case Integer.parse(value) do
      {n, ""} when n > 0 -> n
      _ -> raise ArgumentError, "--workers must be a positive integer or auto"
    end
  end

  defp error(message) do
    Mix.shell().error(message)
    exit({:shutdown, 3})
  end
end
