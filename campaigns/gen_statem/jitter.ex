# What the drivers call before each step. The model has it as it is; on the
# BEAM compare.exs replaces it by one that waits for a random moment.
defmodule GS.Jitter do
  def pause, do: :ok
end
