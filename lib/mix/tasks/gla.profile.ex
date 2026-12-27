defmodule Mix.Tasks.Gla.Profile do
  @shortdoc "Shows where one scenario spends time, including every TLC run"
  @moduledoc """
      mix gla.profile SCENARIO.exs

  Runs a check with the pass cache off. Times start after Mix compiles
  the project. Every TLC run is shown separately, including retries,
  terminal observations and searches for witnesses.

  TLC intervals are estimates from when the VM receives its output.
  A missing milestone leaves the time in the preceding interval. Timings
  include waiting and can be affected by buffering and machine load.
  Exit statuses are those of `mix gla.check` without options.
  """
  use Mix.Task
  alias GlaPlus.{Check, Profile, Scenario}

  @labels %{
    setup: "load scenario",
    compile: "compile scenario files and collect modules",
    translate: "validate and translate",
    prepare: "prepare model and run directory",
    launch: "prepare and launch JVM",
    parse: "parse modules",
    semantic: "semantic analysis",
    initial: "initialize search",
    search: "search",
    report: "report result",
    result: "process output and result",
    trace: "render trace"
  }

  @impl true
  def run(args) do
    case profile(args) do
      :pass -> :ok
      :counterexample -> exit({:shutdown, 1})
      :error -> exit({:shutdown, 3})
      _ -> exit({:shutdown, 2})
    end
  end

  defp profile([path]) do
    Mix.Task.run("compile")
    {result, times} = Profile.measure(fn -> path |> Scenario.load() |> Check.run() end)

    Mix.shell().info(Check.format(result))
    Mix.shell().info("\nWall time in ms (TLC intervals estimated from output)")

    for {phase, us} <- times do
      label =
        case phase do
          {:tlc, config, stage} -> "TLC #{config}  #{@labels[stage]}"
          name -> Map.fetch!(@labels, name)
        end

      row(label, us)
    end

    row("total", Enum.sum_by(times, &elem(&1, 1)))
    result.kind
  rescue
    e -> cannot_run(Exception.message(e))
  catch
    kind, reason -> cannot_run(Exception.format(kind, reason, __STACKTRACE__))
  end

  defp profile(_), do: cannot_run("usage: mix gla.profile SCENARIO.exs")

  defp cannot_run(message) do
    Mix.shell().error("mix gla.profile: " <> message)
    :error
  end

  defp row(label, us) do
    ms = :erlang.float_to_binary(us / 1000, decimals: 1)
    Mix.shell().info(String.pad_leading(ms, 10) <> "  " <> label)
  end
end
