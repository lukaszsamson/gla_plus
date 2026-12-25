defmodule Mix.Tasks.Gla.Bench do
  @shortdoc "Times repeated checks of a scenario"
  @moduledoc """
      mix gla.bench SCENARIO.exs [--repeat N]

  Runs the same scenario three times by default with the pass cache off.
  Wall time includes compilation and preparing the run directory. Translation
  and TLC times are the ones in the check report. A random search reuses
  the first run's seed. Prints the verdict and state counts for each run
  so a quicker failure can be distinguished from a quicker search.
  """
  use Mix.Task
  alias GlaPlus.{Check, Scenario}

  @impl true
  def run(args) do
    {opts, paths, invalid} = OptionParser.parse(args, strict: [repeat: :integer])
    n = Keyword.get(opts, :repeat, 3)

    unless invalid == [] and length(paths) == 1 and n > 0,
      do: Mix.raise("usage: mix gla.bench SCENARIO.exs [--repeat N]")

    Mix.Task.run("compile")
    scenario = Scenario.load(hd(paths))

    {state_label, state_key} =
      if Scenario.random?(scenario),
        do: {"states checked", :checked},
        else: {"distinct states", :distinct}

    Mix.shell().info("run  wall ms  translation ms  TLC ms  #{state_label}  result")

    {times, _} =
      Enum.map_reduce(1..n, scenario, fn i, s ->
        {us, r} = :timer.tc(fn -> Check.run(s) end)
        ms = div(us, 1000)
        stats = r.stats

        Mix.shell().info(
          Enum.join(
            [
              i,
              ms,
              stats[:translate_ms] || "-",
              stats[:tlc_ms] || "-",
              stats[state_key] || "-",
              r.kind,
              r.property || r.reason
            ],
            "  "
          )
        )

        if r.kind in [:unsupported, :inconclusive], do: exit({:shutdown, 2})
        if i == 1 and r.search != :exhaustive, do: Mix.shell().info("search #{inspect(r.search)}")
        {ms, %{s | search: r.search}}
      end)

    sorted = Enum.sort(times)
    median = (Enum.at(sorted, div(n - 1, 2)) + Enum.at(sorted, div(n, 2))) / 2

    Mix.shell().info(
      "Wall time in ms  median #{median}  min #{hd(sorted)}  max #{List.last(sorted)}"
    )
  end
end
