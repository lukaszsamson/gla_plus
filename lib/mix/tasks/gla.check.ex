defmodule Mix.Tasks.Gla.Check do
  @shortdoc "Model checks a GLA+ scenario with TLC"
  @moduledoc """
      mix gla.check scenarios/two_increments.exs

  Compiles the scenario's modules to TLA+, runs TLC and prints the result.
  Exits with status 0 only for a pass.
  """
  use Mix.Task

  @impl true
  def run(paths) do
    Mix.Task.run("compile")

    results =
      for path <- paths do
        result = path |> GlaPlus.Scenario.load() |> GlaPlus.Check.run()
        Mix.shell().info("== #{path}\n" <> GlaPlus.Check.format(result) <> "\n")
        result.kind
      end

    unless Enum.all?(results, &(&1 == :pass)), do: exit({:shutdown, 1})
  end
end
