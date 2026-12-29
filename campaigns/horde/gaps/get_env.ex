# delta_crdt.ex:74 (0.6.6): the default of an option is looked up in the configuration.
defmodule HC.GetEnv do
  def run, do: Application.get_env(:delta_crdt, :prune_dots_after, :infinity)
end
