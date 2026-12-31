defmodule GlaPlus.Node do
  @moduledoc """
  A node of a scenario that stops, and starts again under its name.

      GlaPlus.Node.stop(node(pid))
      GlaPlus.Node.start(node(pid))

  called by a process of another node of the scenario. Both return `:ok`
  when it has happened (a node that is down already, or up, is left as
  it is).

  In the model `stop/1` is the end of the node without notice, as when
  its machine is switched off: its processes end and no `terminate/2`
  runs, its names, tables, timers and `:pg` scopes are gone, and the
  other nodes see what they see of a lost connection (`:noconnection`,
  `nodedown`). They see it at once; a real node can take a moment to
  notice, and a result of a scenario that stops a node lists that among
  its assumptions. `start/1` starts the processes the scenario lists for
  that start of the node (`restart:` of `GlaPlus.Scenario`). They are
  new processes: a pid of the node as it was is the pid of a process
  that is gone. No connection comes back by itself.

  On real nodes somebody has to own the nodes to stop and start them.
  Here that is a harness that polls: a call waits until the harness has
  taken it (`take/0`), done it and said so (`answer/2`). The
  modules `GlaPlus.TwoNodes` and `GlaPlus.ThreeNodes` do that
  with `:peer` nodes. With no harness a call waits for ever.
  """

  @server __MODULE__.Requests

  @doc "Stops `node`, a node of the scenario other than the caller's."
  @spec stop(node()) :: :ok
  def stop(node) when is_atom(node), do: ask(:stop, node)

  @doc "Starts `node` again, with the processes of the scenario's `restart:`."
  @spec start(node()) :: :ok
  def start(node) when is_atom(node), do: ask(:start, node)

  @doc """
  For the harness, called on a node of the scenario: the requests made
  there since the last call, as `{from, :stop | :start, node}`.
  """
  @spec take() :: [{{pid(), reference()}, :stop | :start, node()}]
  def take do
    case Process.whereis(@server) do
      nil ->
        []

      server ->
        ref = make_ref()
        send(server, {:take, self(), ref})

        receive do
          {^ref, requests} -> requests
        after
          5000 -> []
        end
    end
  end

  @doc "For the harness: the request `from` is done, its call returns `value`."
  @spec answer({pid(), reference()}, term()) :: :ok
  def answer({pid, ref}, value) do
    send(pid, {ref, value})
    :ok
  end

  defp ask(op, node) do
    ref = make_ref()
    send(server(), {:ask, {self(), ref}, op, node})

    receive do
      {^ref, value} -> value
    end
  end

  defp server do
    case Process.whereis(@server) do
      nil ->
        pid = spawn(fn -> loop([]) end)

        try do
          Process.register(pid, @server)
          pid
        rescue
          # (another process was first)
          ArgumentError ->
            Process.exit(pid, :kill)
            server()
        end

      pid ->
        pid
    end
  end

  defp loop(requests) do
    receive do
      {:ask, from, op, node} ->
        loop([{from, op, node} | requests])

      {:take, pid, ref} ->
        send(pid, {ref, Enum.reverse(requests)})
        loop([])
    end
  end
end
