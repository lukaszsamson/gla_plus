defmodule Campaign.SignalsView do
  # What a run ends with: the results, and which of the processes started
  # during the run live.
  def ends(view), do: {view.result, for({_, alive?} <- view.started, do: alive?)}
end
