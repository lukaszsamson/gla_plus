defmodule GlaPlus.RealOutcome do
  @moduledoc """
  The outcome of real nodes (`Fix.GroupNodeRestartPeer`) against the
  model's.

  If it is not one the model has, the failure says when each client
  started its clock and every moment of a client that came late (more
  than 150 ms after it was due: a step before it took longer than the
  time to it, as under load). With those, the real run did not follow
  the scenario's timeline, and the difference is about that run, not
  about the model. Such a run is done again, twice at most; a run that
  kept to the timeline and differs fails at once.
  """
  import ExUnit.Assertions, only: [flunk: 1]

  @runs 3

  @doc """
  `run` does the steps on real nodes in `dir`, `ok?` says whether the
  model has what it returned, `expected` is what a failure prints.
  """
  def check(dir, run, ok?, expected, left \\ @runs) do
    File.rm(Path.join(dir, "timeline"))
    result = run.()
    {starts, late} = notes(dir)

    cond do
      ok?.(result) -> :ok
      late != [] and left > 1 -> check(dir, run, ok?, expected, left - 1)
      true -> flunk(message(result, expected, starts, late))
    end
  end

  defp message(result, expected, starts, late) do
    first = starts |> Enum.map(&elem(&1, 1)) |> Enum.min(fn -> 0 end)

    """
    the real nodes ended with
      #{inspect(result)}
    the model with
      #{inspect(expected)}
    clocks started (ms after the first): #{inspect(for {who, at} <- starts, do: {who, at - first})}
    #{moments(late)}
    """
  end

  defp moments([]), do: "every moment came when it was due"

  defp moments(late) do
    "moments that came late (node, moment, ms late): #{Enum.join(late, "; ")}\n" <>
      "(this was run #{@runs} of #{@runs}, and none followed the scenario's timeline)"
  end

  defp notes(dir) do
    lines =
      case File.read(Path.join(dir, "timeline")) do
        {:ok, text} -> String.split(text, "\n")
        _ -> []
      end

    starts =
      for "start " <> rest <- lines,
          [who, at] = String.split(rest),
          do: {who, String.to_integer(at)}

    {starts, for("late " <> rest <- lines, do: rest)}
  end
end
