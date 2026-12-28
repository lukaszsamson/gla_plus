defmodule Mix.Tasks.Gla.Profile do
  @shortdoc "Shows where one scenario spends time, including every TLC run"
  @moduledoc """
      mix gla.profile SCENARIO.exs
      mix gla.profile --suite PHASES.tsv [PHASES.tsv ...]

  Runs a check with the pass cache off. Times start after Mix compiles
  the project. Every TLC run is shown separately, including retries,
  terminal observations and searches for witnesses.

  TLC intervals are estimates from when the VM receives its output.
  A missing milestone leaves the time in the preceding interval. Timings
  include waiting and can be affected by buffering and machine load.
  Exit statuses are those of `mix gla.check` without options.

  With `GLA_PHASES` set to an absolute file name, each test partition
  appends one line for every finished or timed out `TLC.run/2`. Use
  `--suite` to sum those times and count JVM launches, by partition
  and configuration. This reads the files without running checks.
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

  defp profile(["--suite" | paths]) when paths != [] do
    rows = Enum.flat_map(paths, &read/1)
    if rows == [], do: raise("no TLC calls recorded")

    Mix.shell().info("TLC calls and JVM launches, summed phase times in seconds")
    columns = ~w(calls JVMs shared fallback timeout) ++ Profile.phases() ++ [:total]
    line("group", columns)
    summary("all", rows)

    for by <- [:partition, :config],
        {group, calls} <- Enum.sort(Enum.group_by(rows, &Map.fetch!(&1, by))) do
      summary("#{by} #{group}", calls)
    end

    :pass
  rescue
    e -> cannot_run(Exception.message(e))
  end

  defp profile([path]) when path != "--suite" do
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

  defp profile(_), do: cannot_run("usage: mix gla.profile SCENARIO.exs | --suite PHASES.tsv ...")

  defp read(path) do
    for {line, i} <- Enum.with_index(File.stream!(path), 1) do
      fields = String.split(String.trim_trailing(line, "\n"), "\t")

      with [part, _dir, cfg, mode, status | times] <- fields,
           true <- mode in ~w(fresh shared fallback) and status in ~w(finished timeout),
           true <- length(times) == length(Profile.phases()) do
        %{
          partition: part,
          config: cfg,
          mode: mode,
          status: status,
          times: Enum.map(times, &String.to_integer/1)
        }
      else
        _ -> raise "invalid phase record at #{path}:#{i}"
      end
    end
  end

  defp summary(label, calls) do
    n = length(calls)
    shared = Enum.count(calls, &(&1.mode == "shared"))
    fallback = Enum.count(calls, &(&1.mode == "fallback"))
    timeout = Enum.count(calls, &(&1.status == "timeout"))
    totals = calls |> Enum.map(& &1.times) |> Enum.zip_with(&Enum.sum/1)

    seconds =
      for us <- totals ++ [Enum.sum(totals)],
          do: :erlang.float_to_binary(us / 1_000_000, decimals: 3)

    line(label, [n, n - shared, shared, fallback, timeout | seconds])
  end

  defp line(label, cells) do
    Mix.shell().info(
      String.pad_trailing(label, 24) <>
        Enum.map_join(cells, &String.pad_leading(to_string(&1), 10))
    )
  end

  defp cannot_run(message) do
    Mix.shell().error("mix gla.profile: " <> message)
    :error
  end

  defp row(label, us) do
    ms = :erlang.float_to_binary(us / 1000, decimals: 1)
    Mix.shell().info(String.pad_leading(ms, 10) <> "  " <> label)
  end
end
