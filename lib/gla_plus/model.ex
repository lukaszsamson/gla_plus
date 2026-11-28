defmodule GlaPlus.Model do
  @moduledoc """
  Functions for scenario code that only mean something under the model
  checker.
  """

  @doc """
  One of `options`. The model checker explores every one of them.

  On the BEAM it replays the choices put in the process dictionary under
  `:gla_choices` (a list, consumed from the front), so that a schedule the
  checker found can be run for real; without that it raises.
  """
  @spec choose([option, ...]) :: option when option: term()
  def choose(options) when is_list(options) and options != [] do
    case Process.get(:gla_choices) do
      [choice | rest] ->
        Process.put(:gla_choices, rest)

        if choice in options,
          do: choice,
          else: raise(ArgumentError, "#{inspect(choice)} is not among #{inspect(options)}")

      _ ->
        raise "GlaPlus.Model.choose/1 needs the model checker, or choices to replay in :gla_choices"
    end
  end
end
