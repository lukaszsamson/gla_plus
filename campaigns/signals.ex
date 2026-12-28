# One check of a campaign that is a script (task_supervisor, requests,
# registry, partitions).
#
# By default it runs the scenario as written, prints the report and insists on
# the expected verdict. campaigns/local_order/ sets SIGNALS and gets one
# line for each check in place of that, whatever the verdict:
#   name | mode | verdict | distinct states | seconds | ends
# SIGNALS=async|all: async_signals: true or :all
# ONLY=NAME: this scenario alone. LIST=1: the names alone, nothing is run
# ENDS=1: every law dropped, so that the ends of all runs are there to
#   compare also where a law fails
# TLC_TIMEOUT: seconds. OUT: the directory for the report and the ends
defmodule Campaign.Signals do
  alias GlaPlus.Check

  # `expected`: :pass, or the property that the counterexample must be of
  def check(scenario, expected) do
    only = System.get_env("ONLY")

    cond do
      System.get_env("LIST") ->
        IO.puts("NAME #{scenario.name}")

      signals = System.get_env("SIGNALS") ->
        if only in [nil, scenario.name], do: compare(scenario, signals)

      true ->
        insist(scenario, expected)
    end
  end

  defp insist(scenario, expected) do
    result = Check.run(scenario)
    IO.puts("#{scenario.name}\n" <> Check.format(result))

    if expected == :pass do
      true = result.kind == :pass and result.exhaustive
    else
      true = result.kind == :counterexample and result.property == expected
    end

    result
  end

  defp compare(scenario, signals) do
    ends? = System.get_env("ENDS") == "1"
    mode = signals <> if(ends?, do: ".ends_only", else: "")

    more = %{
      name: "#{scenario.name}_#{String.replace(mode, ".", "_")}",
      files: scenario.files ++ [Path.join(__DIR__, "signals_view.ex")],
      async_signals: %{"async" => true, "all" => :all}[signals],
      observe: {Campaign.SignalsView, :ends},
      timeout: String.to_integer(System.get_env("TLC_TIMEOUT") || "300")
    }

    no_laws = %{
      invariants: [],
      cover: [],
      cover_finally: [],
      finally: [],
      checks: [],
      allow_crash: true,
      skip_generic: ["NoWaitCycle"]
    }

    started = System.monotonic_time(:millisecond)

    result =
      scenario |> Map.merge(more) |> Map.merge(if(ends?, do: no_laws, else: %{})) |> Check.run()

    seconds = (System.monotonic_time(:millisecond) - started) / 1000

    verdict =
      case result.kind do
        :pass -> if result.exhaustive, do: "PASS", else: "PASS(not exhaustive)"
        :counterexample -> "COUNTEREXAMPLE #{result.property}"
        kind -> "#{kind |> to_string() |> String.upcase()} #{result.reason || result.property}"
      end

    ends =
      result.terminals &&
        result.terminals |> Enum.map(&inspect(&1, limit: :infinity)) |> Enum.sort()

    out = System.fetch_env!("OUT")
    File.mkdir_p!(out)
    base = Path.join(out, "#{scenario.name}.#{mode}")
    File.write!(base <> ".txt", Check.format(result))

    File.write!(
      base <> ".ends",
      Enum.join(ends || ["unknown: #{result.terminals_reason}"], "\n") <> "\n"
    )

    [
      scenario.name,
      mode,
      verdict |> String.replace(~r/\s+/, " ") |> String.slice(0, 200),
      result.stats[:distinct] || "-",
      Float.round(seconds, 1),
      if(ends, do: "#{length(ends)} ends", else: "ends unknown")
    ]
    |> Enum.join(" | ")
    |> IO.puts()

    result
  end
end
