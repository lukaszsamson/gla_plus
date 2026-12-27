defmodule Mix.Tasks.Gla.Coverage do
  @shortdoc "Reports branches and clauses reached in a bounded exploration"
  @moduledoc """
      mix gla.coverage SCENARIO.exs

  Explores the scenario with one worker and node steps apart. Reports
  alternatives from `files:` and `modules:` taken in a step of the model.
  The scenario's properties, observation and deadlock checks are left out
  so a counterexample does not stop the search.

  Exit status 0 means the exploration completed within bounds, 2 means
  incomplete coverage and 3 a command error. Use `mix gla.check` for a verdict.
  """
  use Mix.Task
  alias GlaPlus.{Coverage, Scenario}

  @impl true
  def run([path]) do
    Mix.Task.run("compile")
    Mix.shell().info("Branch coverage only. Skipping properties and observations.")
    report = path |> Scenario.load() |> Coverage.run()
    Mix.shell().info(Coverage.format(report))
    if report.incomplete, do: exit({:shutdown, 2}), else: :ok
  rescue
    e -> error(Exception.message(e))
  end

  def run(_), do: error("usage: mix gla.coverage SCENARIO.exs")

  defp error(message) do
    Mix.shell().error(message)
    exit({:shutdown, 3})
  end
end
