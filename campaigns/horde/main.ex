# What the check of Horde's branch main needs besides (check.exs adds it when the beams have the
# module): the transport is called by the name that is in the registry's table.
defmodule HC.Main do
  def callbacks, do: [{Horde.ClusterTransport.Erlang, :process_status}]
end
