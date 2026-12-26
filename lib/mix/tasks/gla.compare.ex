defmodule Mix.Tasks.Gla.Compare do
  @shortdoc "Compares two scenario results, including the trace and state counts"
  @moduledoc """
      mix gla.compare BEFORE.exs AFTER.exs

  Runs both scenarios without the pass cache. Compares verdicts, assumptions,
  coverage, terminal observations, traces and state counts. Timing and run
  directories are ignored. Use a single worker and explicit random seeds
  for repeatable results.

  For traces, states and sorted terminal observations, the report shows
  the first differing entry (counting from 1). A missing entry at the
  end is shown as `<end>`.

  Once Mix has loaded the task, status 0 means the compared fields agree
  and 1 means they differ. Neither implies that a scenario passed.
  Unsupported or inconclusive checks exit with status 2. Invalid arguments
  and failures to compile or run a scenario exit with status 3. Equal
  observations do not prove program equivalence.
  """
  use Mix.Task
  alias GlaPlus.{Check, Comparison, Scenario}

  @impl true
  def run(args) do
    case compare(args) do
      0 -> :ok
      status -> exit({:shutdown, status})
    end
  end

  # Only an actual difference should give status 1. Mix also uses 1 for
  # compilation errors, and a scenario file can itself raise or exit.
  defp compare([before, later]) do
    Mix.Task.run("compile")

    with {:ok, left} <- check(before), {:ok, right} <- check(later) do
      changes = for {key, value} <- left, value !== right[key], do: key

      if changes == [] do
        Mix.shell().info("The compared results agree.")
        0
      else
        for key <- Enum.sort(changes) do
          Mix.shell().info(difference(key, left[key], right[key]))
        end

        1
      end
    end
  rescue
    e in Mix.Error -> cannot_run(Exception.message(e))
    e -> cannot_run(Exception.format(:error, e, __STACKTRACE__))
  catch
    kind, reason -> cannot_run(Exception.format(kind, reason, __STACKTRACE__))
  end

  defp compare(_), do: cannot_run("usage: mix gla.compare BEFORE.exs AFTER.exs")

  defp cannot_run(message) do
    Mix.shell().error("mix gla.compare: " <> message)
    3
  end

  defp check(path) do
    result = Check.run(Scenario.load(path))
    Mix.shell().info("#{path}  #{result.kind}  #{result.property || result.reason}")

    if result.kind in [:unsupported, :inconclusive] do
      2
    else
      extra = Map.take(result, [:assumptions, :search, :elixir_terminals])
      {:ok, Map.merge(Comparison.facts(result), extra)}
    end
  end

  @entry %{trace: "step", states: "state", terminals: "sorted observation"}
  defp difference(key, a, b) when is_map_key(@entry, key) and is_list(a) and is_list(b),
    do: first("#{key} (first differing #{@entry[key]}", a, b, 1)

  defp difference(key, a, b), do: detail(to_string(key), a, b)

  defp first(label, [x | xs], [x | ys], n), do: first(label, xs, ys, n + 1)
  defp first(label, [x | _], [y | _], n), do: detail("#{label} #{n})", x, y)
  defp first(label, [x | _], [], n), do: lines("#{label} #{n})", short(x), "<end>")
  defp first(label, [], [y | _], n), do: lines("#{label} #{n})", "<end>", short(y))

  # The common prefix of an improper list can end on a non-list tail.
  defp first(label, x, y, n), do: detail("#{label} #{n}, tail)", x, y)

  defp detail(label, a, b) do
    left = short(a)
    right = short(b)
    if left == right, do: focus(label, a, b), else: lines(label, left, right)
  end

  # A single state or observation can itself be too long for inspect.
  # Descend only when truncation would hide the difference.
  defp focus(label, a, b) when is_map(a) and is_map(b) do
    key = Enum.find(Map.keys(a) ++ Map.keys(b), &(Map.fetch(a, &1) !== Map.fetch(b, &1)))
    field = "#{label}[#{short(key)}]"

    case {Map.fetch(a, key), Map.fetch(b, key)} do
      {{:ok, x}, {:ok, y}} -> detail(field, x, y)
      {{:ok, x}, :error} -> lines(field, short(x), "<missing>")
      {:error, {:ok, y}} -> lines(field, "<missing>", short(y))
    end
  end

  defp focus(label, a, b) when is_tuple(a) and is_tuple(b),
    do: first("#{label} (tuple element", Tuple.to_list(a), Tuple.to_list(b), 1)

  defp focus(label, a, b) when is_list(a) and is_list(b),
    do: first("#{label} (list item", a, b, 1)

  defp focus(label, a, b) when is_binary(a) and is_binary(b) do
    offset = :binary.longest_common_prefix([a, b])
    start = max(0, offset - 30)
    snippet = fn str -> inspect(binary_part(str, start, min(70, byte_size(str) - start))) end
    lines("#{label} (byte #{offset + 1})", snippet.(a), snippet.(b))
  end

  defp focus(label, _, _), do: "#{label} differs beyond the displayed precision"

  defp lines(label, a, b), do: "#{label}\n  before  #{a}\n  after   #{b}"

  defp short(value) do
    text = inspect(value, limit: 20, printable_limit: 250, structs: false)
    if byte_size(text) > 400, do: String.slice(text, 0, 300) <> "...", else: text
  end
end
