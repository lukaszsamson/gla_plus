defmodule Mix.Tasks.Gla.Survey do
  @shortdoc "Reports how much of compiled applications GLA+ could translate"
  @moduledoc """
      mix gla.survey name=path/to/ebin [name=path/to/ebin ...]

  Static survey of behaviour callbacks; see `GlaPlus.Survey`. By default
  only calls inside the callback's own module are followed; set
  GLA_SURVEY_DEPTH=app to follow calls into the whole application, and
  GLA_SURVEY_DETAIL=1 to list every callback.
  """
  use Mix.Task

  @impl true
  def run(args) do
    Mix.Task.run("compile")

    projects =
      for arg <- args do
        [name, ebin] = String.split(arg, "=", parts: 2)
        depth = if System.get_env("GLA_SURVEY_DEPTH") == "app", do: :app, else: :module
        {name, GlaPlus.Survey.run(ebin, depth)}
      end

    Mix.shell().info(GlaPlus.Survey.report(projects))

    for {name, rows} <- projects, System.get_env("GLA_SURVEY_DETAIL") do
      Mix.shell().info("\n#{name}")

      for row <- Enum.sort_by(rows, &{length(&1.issues), inspect(&1.module)}) do
        Mix.shell().info(
          "  #{inspect(row.module)}.#{row.callback} (#{row.behaviour}): #{if row.issues == [], do: "OK", else: row.issues |> Enum.map(&elem(&1, 1)) |> Enum.sort() |> Enum.join("; ")}"
        )
      end
    end
  end
end
