defmodule GlaPlus.Models.Global do
  @moduledoc """
  The locks of `:global` as the model has them, on one node: a lock on a
  resource is held by one requester and is gone when the process that
  set it is.

  Modelled: `set_lock/1,2,3` and `del_lock/1,2`. A lock that is taken is
  refused when no retries are asked for; waiting for it (any other
  number of retries) is not modelled and stops the check. The list of
  nodes is `[node()]` or empty (an empty list locks and releases
  nothing, as in `global.erl`); any other list stops the check. Names
  (`register_name`, `whereis_name`) are not modelled.

  Not meant to be called on the BEAM.
  """
  alias GlaPlus.Prelude, as: K

  def set_lock(id), do: K.gl_set(id, :infinity)
  def set_lock(id, nodes), do: set_lock(id, nodes, :infinity)

  def set_lock({_resource, _requester} = id, nodes, retries)
      when retries == :infinity or (is_integer(retries) and retries >= 0) do
    case here(nodes) do
      # (global.erl: set_lock(_Id, [], _Retries, _Times) -> true)
      false -> true
      true -> K.gl_set(id, retries)
    end
  end

  def del_lock(id), do: K.gl_del(id)

  def del_lock({_resource, _requester} = id, nodes) do
    case here(nodes) do
      false -> true
      true -> K.gl_del(id)
    end
  end

  # Is this node asked for? The model has one node.
  defp here([]), do: false
  defp here([n]) when n == node(), do: true
  defp here(_), do: K.unsupported(:global_nodes)
end
