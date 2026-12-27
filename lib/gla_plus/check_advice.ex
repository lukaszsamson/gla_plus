defmodule GlaPlus.CheckAdvice do
  @moduledoc false

  # Display only. Match the reasons and limits printed by Check, never
  # the names or rendered values supplied by the program or a cover.
  # An unfamiliar reason gets no suggestion.
  def hints(%{kind: kind} = result, scenario)
      when kind in [:inconclusive, :pass, :not_covered, :no_violation_found] do
    messages = if kind == :inconclusive, do: [result.reason | result.limits], else: result.limits

    limits =
      for message <- messages,
          text = hint(message, scenario.bounds),
          text != nil,
          uniq: true,
          do: text

    limits ++ search(result) ++ coverage(kind)
  end

  def hints(_, _), do: []

  defp search(%{search: {:random, _}}) do
    [
      "Random runs sample schedules. For an exhaustive search, omit --random and remove any random search setting in the scenario."
    ]
  end

  defp search(_), do: []

  defp coverage(:not_covered) do
    [
      "Check whether the clients can reach the missing condition. A cover_finally entry must hold at the end of a run."
    ]
  end

  defp coverage(_), do: []

  defp hint("mailbox bound exceeded at " <> _, b),
    do:
      "Raise bounds.max_mailbox (currently #{b.max_mailbox}) to explore longer queues. Check for a sender outpacing its receiver."

  defp hint("clock bound exceeded at " <> _, b),
    do:
      "The next clock value exceeds bounds.max_int (currently #{b.max_int}). Raise it to include the next deadline."

  defp hint("integer bound exceeded " <> _, b),
    do:
      "Check both bounds.min_int (#{b.min_int}) and bounds.max_int (#{b.max_int}). Intermediate results also have to fit."

  defp hint("stack bound exceeded at " <> _, b),
    do:
      "Raise bounds.max_stack (currently #{b.max_stack}) or check the trace for unbounded recursion."

  defp hint("TLC did not finish within " <> _, _),
    do:
      "Increase --timeout in seconds to give each TLC run more wall time. This does not change modelled time."

  defp hint("vacuous: none of the " <> _, _),
    do: "Increase the random search depth to give clients more steps to finish."

  defp hint("vacuous: no run reaches " <> _, _),
    do:
      "Check which clients can finish and which processes exit. Only add an exit to expect_exit if that process and reason are intentional."

  defp hint("several uses of shared tables ran as one step" <> _, _),
    do:
      "The search did not interleave these ETS operations. Try calling them directly outside the library callback."

  defp hint("the budget of call timeouts " <> _, b),
    do:
      "Try max_call_timeouts: #{b.max_call_timeouts + 1} in bounds to allow one more call timeout per run."

  defp hint("the timer budget " <> _, b), do: timer(b)
  defp hint("timers never fire " <> _, b), do: timer(b)

  defp hint("the integer " <> value, _) do
    if String.ends_with?(value, " exceeds TLC's range"),
      do:
        "This literal exceeds TLC's integer range. Raising the scenario's bounds cannot represent it."
  end

  defp hint("binary integer exceeds TLC's range", _),
    do:
      "The binary integer exceeds the range supported by the model. Raising the scenario's bounds cannot represent it."

  defp hint(message, b) when is_binary(message) do
    if String.ends_with?(message, "spare processes (max_spawns) are used"),
      do:
        "Raise bounds.max_spawns (currently #{b.max_spawns}). Include processes started by supervisors and library calls."
  end

  defp hint(_, _), do: nil

  defp timer(b),
    do:
      "Try max_timer_fires: #{b.max_timer_fires + 1} in bounds to allow one more firing per run. Check any per-site timer_budgets too."
end
