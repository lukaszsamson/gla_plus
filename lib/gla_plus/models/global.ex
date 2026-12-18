defmodule GlaPlus.Models.Global do
  @moduledoc """
  A lock is held separately on each requested node. Callers with the
  same requester id can share it. A request can acquire one
  lock before another node refuses it, in which case OTP releases the
  locks that succeeded. Retries use OTP's random backoff.
  Connected name servers share registrations and resolve conflicting names
  when a partition heals.

  Not meant to be called on the BEAM.
  """
  import Kernel, except: [send: 2]
  alias GlaPlus.Prelude, as: K

  def register_name(name, pid), do: register_name(name, pid, {:global, :random_exit_name})

  def register_name(name, pid, method) when is_pid(pid),
    do: finish(K.gn_register(name, pid, resolver(method)))

  def re_register_name(name, pid), do: re_register_name(name, pid, {:global, :random_exit_name})

  def re_register_name(name, pid, method) when is_pid(pid),
    do: finish(K.gn_replace(name, pid, resolver(method)))

  defp resolver({:global, method} = resolver)
       when method in [:random_exit_name, :random_notify_name, :notify_all_name],
       do: resolver

  defp resolver({mod, fun}) when is_atom(mod) and is_atom(fun),
    do: resolver(fn name, remote, local -> apply(mod, fun, [name, remote, local]) end)

  defp resolver(fun) when is_function(fun, 3) do
    callback = fn name, remote, local ->
      try do
        fun.(name, remote, local)
      catch
        :throw, value -> value
        _, _ -> :none
      end
    end

    {fun, callback}
  end

  def random_exit_name(_name, a, b) do
    {winner, loser} = minmax(a, b)
    Process.exit(loser, :kill)
    winner
  end

  def random_notify_name(name, a, b) do
    {winner, loser} = minmax(a, b)
    Kernel.send(loser, {:global_name_conflict, name})
    winner
  end

  def notify_all_name(name, a, b) do
    Kernel.send(a, {:global_name_conflict, name, b})
    Kernel.send(b, {:global_name_conflict, name, a})
    :none
  end

  defp minmax(a, b), do: if(node(a) < node(b), do: {a, b}, else: {b, a})

  defp finish(:pending), do: K.gn_done()
  defp finish(value), do: value

  def unregister_name(name) do
    finish(K.gn_remove(name))
    :ok
  end

  def whereis_name(name), do: K.gn_lookup(name)
  def registered_names, do: enumerate(K.gn_names())
  def sync, do: K.gn_sync()

  # ETS does not specify a traversal order.
  defp enumerate([]), do: []
  defp enumerate([one]), do: [one]

  defp enumerate(names) do
    first = GlaPlus.Model.choose(names)
    [first | enumerate(List.delete(names, first))]
  end

  def send(name, msg) do
    case whereis_name(name) do
      :undefined ->
        exit({:badarg, {name, msg}})

      pid ->
        Kernel.send(pid, msg)
        pid
    end
  end

  def trans(id, fun), do: trans(id, fun, [node() | Node.list()])
  def trans(id, fun, nodes), do: trans(id, fun, nodes, :infinity)

  # (global.erl: the lock, the function, the lock given back whatever
  # the function does; :aborted when the lock is not got)
  def trans(id, fun, nodes, retries) do
    if set_lock(id, nodes, retries) do
      try do
        fun.()
      after
        del_lock(id, nodes)
      end
    else
      :aborted
    end
  end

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
  defp try_lock(id, [site]), do: request(:set, id, site) != false

  # global:local_lock_check/2 before the requests go to the servers.
  defp try_lock(id, sites) when length(sites) in [2, 3] do
    if node() in sites and not K.gl_available(id, node()) do
      false
    else
      collect(id, order(sites), [], true)
    end
  end

  defp try_lock(_id, _sites), do: K.unsupported(:global_nodes)

  # All the servers get a request, even after the first refusal.
  # Only affirmative replies count for rollback. BadNodes are ignored.
  defp collect(_id, [], _granted, true), do: true

  defp collect(id, [], granted, false) do
    release(id, order(granted))
    false
  end

  defp collect(id, [site | rest], granted, ok) do
    case request(:set, id, site) do
      true -> collect(id, rest, [site | granted], ok)
      false -> collect(id, rest, granted, false)
      :noconnection -> collect(id, rest, granted, ok)
    end
  end

  def del_lock(id), do: del_lock(id, [node() | Node.list()])
  def del_lock({_, _} = id, nodes), do: release(id, order(sites(nodes)))

  defp release(_, []), do: true

  defp release(id, [site | rest]) do
    request(:del, id, site)
    release(id, rest)
  end

  defp order([]), do: []
  defp order([site]), do: [site]
  defp order([a, b]), do: GlaPlus.Model.choose([[a, b], [b, a]])

  defp order([a, b, c]) do
    GlaPlus.Model.choose([[a, b, c], [a, c, b], [b, a, c], [b, c, a], [c, a, b], [c, b, a]])
  end

  defp order(_), do: K.unsupported(:global_nodes)

  # multi_call monitors each remote server before sending with :noconnect.
  # A lost connection puts the node in BadNodes, which global ignores.
  defp request(op, id, site) do
    if site == node() do
      lock_op(op, id, site)
    else
      K.gl_contact(site)
      reply = lock_op(op, id, site)
      K.gl_reply(reply)
    end
  end

  defp lock_op(:set, id, site), do: K.gl_set(id, site)
  defp lock_op(:del, id, site), do: K.gl_del(id, site)

  defp sites(nodes) when is_list(nodes) do
    unless Enum.all?(nodes, &is_atom/1), do: :erlang.error(:badarg)

    if node() == :nonode@nohost do
      if node() in nodes, do: [node()], else: []
    else
      Enum.uniq(nodes)
    end
  end

  defp sites(_), do: :erlang.error(:badarg)
end
