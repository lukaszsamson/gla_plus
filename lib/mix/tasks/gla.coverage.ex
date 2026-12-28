defmodule Mix.Tasks.Gla.Coverage do
  @shortdoc "Reports branches and clauses reached in a bounded exploration"
  @moduledoc """
      mix gla.coverage SCENARIO.exs [--workers N]

  Uses the scenario's worker count (default 1). Override it with
  `--workers N` or `--workers auto` for one thread per core.

  Explores the scenario with node steps apart. Reports
  alternatives from `files:` and `modules:` taken in a step of the model.
  The scenario's properties, observation and deadlock checks are left out
  so a counterexample does not stop the search.

  Exit status 0 means the exploration completed within bounds, 2 means
  incomplete coverage and 3 a command error. Use `mix gla.check` for a verdict.
  """
  use Mix.Task
  alias GlaPlus.{Coverage, Scenario}

  @impl true
  def run(args) do
    {opts, paths, invalid} = OptionParser.parse(args, strict: [workers: :string])

    unless match?([_], paths) and invalid == [],
      do: error("usage: mix gla.coverage SCENARIO.exs [--workers N]")

    [path] = paths
    Mix.Task.run("compile")
    Mix.shell().info("Branch coverage only. Skipping properties and observations.")
    scenario = Scenario.load(path)
    workers = if opts[:workers], do: workers(opts[:workers]), else: scenario.workers
    report = Coverage.run(%{scenario | workers: workers})
    Mix.shell().info(Coverage.format(report))
    if report.incomplete, do: exit({:shutdown, 2}), else: :ok
  rescue
    e -> error(Exception.message(e))
  end

  defp workers("auto"), do: "auto"

  defp workers(value) do
    case Integer.parse(value) do
      {n, ""} when n > 0 -> n
      _ -> error("--workers must be a positive integer or auto")
    end
  end

  defp error(message) do
    Mix.shell().error(message)
    exit({:shutdown, 3})
  end
end
