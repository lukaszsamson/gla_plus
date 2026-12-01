defmodule GlaPlus.Models.Global do
  @moduledoc """
  A lock is held separately on each requested node. Callers with the
  same requester id can share it. A two-node request can acquire one
  lock before the other node refuses it, in which case OTP releases the
  locks that succeeded. A contended call with retries stops the check.
  Distributed names are outside this model.

  Not meant to be called on the BEAM.
  """
  alias GlaPlus.Prelude, as: K

  def set_lock(id), do: set_lock(id, [node() | Node.list()])
  def set_lock(id, nodes), do: set_lock(id, nodes, :infinity)

  def set_lock({_, _} = id, nodes, retries)
      when retries == :infinity or (is_integer(retries) and retries >= 0) do
    case sites(nodes) do
      [] ->
        true

      [site] ->
        result(K.gl_set(id, site), retries)

      [a, b] ->
        # global:local_lock_check/2 before the requests go to both servers.
        if (node() == a or node() == b) and not K.gl_available(id, node()) do
          result(false, retries)
        else
          [first, second] = GlaPlus.Model.choose([[a, b], [b, a]])
          one = K.gl_set(id, first)
          two = K.gl_set(id, second)
          if one and not two, do: K.gl_del(id, first)
          if two and not one, do: K.gl_del(id, second)
          result(one and two, retries)
        end

      _ ->
        K.unsupported(:global_nodes)
    end
  end

  defp result(true, _), do: true
  defp result(false, 0), do: false
  defp result(false, _), do: K.unsupported(:global_wait)

  def del_lock(id), do: del_lock(id, [node() | Node.list()])

  def del_lock({_, _} = id, nodes) do
    case sites(nodes) do
      [] ->
        true

      [site] ->
        K.gl_del(id, site)

      [a, b] ->
        [first, second] = GlaPlus.Model.choose([[a, b], [b, a]])
        K.gl_del(id, first)
        K.gl_del(id, second)

      _ ->
        K.unsupported(:global_nodes)
    end
  end

  defp sites(nodes) when is_list(nodes) do
    if Enum.all?(nodes, &is_atom/1), do: Enum.uniq(nodes), else: :erlang.error(:badarg)
  end

  defp sites(_), do: :erlang.error(:badarg)
end
