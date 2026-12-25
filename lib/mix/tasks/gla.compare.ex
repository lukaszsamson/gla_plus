defmodule Mix.Tasks.Gla.Compare do
  @shortdoc "Compares two scenario results, including the trace and state counts"
  @moduledoc """
      mix gla.compare BEFORE.exs AFTER.exs

  Runs both scenarios without the pass cache. Compares verdicts, assumptions,
  coverage, terminal observations, traces and state counts. Timing and run
  directories are ignored. Use a single worker and explicit random seeds
  for repeatable results.

  Status 0 means the compared fields agree, 1 means they differ. Neither
  status implies that a scenario passed. Unsupported or inconclusive checks
  exit with status 2. Equal observations do not prove program equivalence.
  """
  use Mix.Task
  alias GlaPlus.{Check, Comparison, Scenario}

  @impl true
  def run([before, later]) do
    Mix.Task.run("compile")

    [left, right] =
      for path <- [before, later] do
        result = Check.run(Scenario.load(path))
        Mix.shell().info("#{path}  #{result.kind}  #{result.property || result.reason}")

        if result.kind in [:unsupported, :inconclusive], do: exit({:shutdown, 2})

        result
        |> Comparison.facts()
        |> Map.merge(Map.take(result, [:assumptions, :search, :elixir_terminals]))
      end

    changes = for {key, value} <- left, value !== right[key], do: key

    if changes == [] do
      Mix.shell().info("The compared results agree.")
    else
      for key <- Enum.sort(changes) do
        Mix.shell().info("#{key}\n  before  #{short(left[key])}\n  after   #{short(right[key])}")
      end

      exit({:shutdown, 1})
    end
  end

  def run(_), do: Mix.raise("usage: mix gla.compare BEFORE.exs AFTER.exs")

  defp short(value), do: inspect(value, limit: 20, printable_limit: 250)
end
