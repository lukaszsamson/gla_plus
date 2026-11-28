defmodule GlaPlus.Models.Global do
  @moduledoc """
  The locks of `:global` as the model has them, on one node: a lock on a
  resource is held by one requester and is gone when the process that
  set it is.

  Modelled: `set_lock/1,2,3` and `del_lock/1,2`. A lock that is taken is
  refused when no retries are asked for; waiting for it (any other
  number of retries) is not modelled and stops the check. Names
  (`register_name`, `whereis_name`) are not modelled.

  Not meant to be called on the BEAM.
  """
  alias GlaPlus.Prelude, as: K

  def set_lock(id), do: K.gl_set(id, :infinity)
  def set_lock(id, _nodes), do: K.gl_set(id, :infinity)
  def set_lock(id, _nodes, retries), do: K.gl_set(id, retries)
  def del_lock(id), do: K.gl_del(id)
  def del_lock(id, _nodes), do: K.gl_del(id)
end
