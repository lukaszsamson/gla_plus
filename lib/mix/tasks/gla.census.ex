defmodule Mix.Tasks.Gla.Census do
  @shortdoc "Census of process code in compiled applications and what blocks it"
  @moduledoc """
      mix gla.census name=path/to/ebin [name=path/to/ebin ...]

  See `GlaPlus.Census`. Environment:

    * `GLA_CENSUS_DEPTH=deep` follows calls through the whole application
      instead of counting other modules as places for a stub;
    * `GLA_CENSUS_ONLY=app1,app2` restricts the report;
    * `GLA_CENSUS_APPS=1` lists every application with its version;
    * `GLA_CENSUS_DETAIL=8` lists the eight most frequent exact calls for
      each missing feature.
  """
  use Mix.Task

  @impl true
  def run(args) do
    Mix.Task.run("compile")

    apps =
      for arg <- args do
        [name, ebin] = String.split(arg, "=", parts: 2)
        {name, ebin}
      end

    results = GlaPlus.Census.collect_all(apps)

    opts = [
      depth: if(System.get_env("GLA_CENSUS_DEPTH") == "deep", do: :deep, else: :local),
      apps:
        System.get_env("GLA_CENSUS_ONLY") && String.split(System.get_env("GLA_CENSUS_ONLY"), ","),
      detail: String.to_integer(System.get_env("GLA_CENSUS_DETAIL", "0"))
    ]

    Mix.shell().info(GlaPlus.Census.report(results, opts))

    if System.get_env("GLA_CENSUS_APPS") do
      Mix.shell().info("\nApplications\n" <> Enum.join(GlaPlus.Census.manifest(results), "\n"))
    end
  end
end
