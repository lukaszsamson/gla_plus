defmodule GlaPlus.Models.Global do
  @moduledoc """
  A lock is held separately on each requested node. Callers with the
  same requester id can share it. A two-node request can acquire one
  lock before the other node refuses it, in which case OTP releases the
  locks that succeeded. Retries use OTP's random backoff.
  Distributed names are outside this model.

  Not meant to be called on the BEAM.
  """
  alias GlaPlus.Prelude, as: K

  def set_lock(id), do: set_lock(id, [node() | Node.list()])
  def set_lock(id, nodes), do: set_lock(id, nodes, :infinity)

  def set_lock({_, _} = id, nodes, retries)
      when retries == :infinity or (is_integer(retries) and retries >= 0) do
    acquire(id, sites(nodes), retries, 1)
  end

  defp acquire(id, sites, retries, attempt) do
    case try_lock(id, sites) do
      true ->
        true

      false when retries == 0 ->
        false

      false ->
        delay = GlaPlus.Model.choose(K.gl_retry_delays(attempt))

        receive do
        after
          delay -> acquire(id, sites, remaining(retries), min(attempt + 1, 6))
        end
    end
  end

  defp remaining(:infinity), do: :infinity
  defp remaining(retries), do: retries - 1

  defp try_lock(_id, []), do: true
  defp try_lock(id, [site]), do: K.gl_set(id, site)

  defp try_lock(id, [a, b]) do
    # global:local_lock_check/2 before the requests go to both servers.
    if (node() == a or node() == b) and not K.gl_available(id, node()) do
      false
    else
      [first, second] = GlaPlus.Model.choose([[a, b], [b, a]])
      one = K.gl_set(id, first)
      two = K.gl_set(id, second)
      if one and not two, do: K.gl_del(id, first)
      if two and not one, do: K.gl_del(id, second)
      one and two
    end
  end

  defp try_lock(_id, _sites), do: K.unsupported(:global_nodes)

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
