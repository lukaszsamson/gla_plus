defmodule GlaPlus.Diff.Nodes do
  @moduledoc false

  alias GlaPlus.{Diff, NodeRestarts}

  # The controller stays outside the mesh. The runners use
  # the peer's standard I/O channel, including after a disconnect.
  def run(s, beams, index, timeout, mode) do
    sides = Keyword.keys(s.nodes)
    numbers = Map.new(Enum.with_index(sides, 1))
    id = "#{System.pid()}_#{System.unique_integer([:positive])}"
    shared = length(sides) == 2 or s.connect_all

    NodeRestarts.with_nodes(
      sides,
      &boot(Map.fetch!(numbers, &1), id, shared, s.auto_connect),
      fn started ->
        peers = Map.new(Enum.zip(sides, started))
        names = Map.new(peers, fn {side, {_, name}} -> {name, side} end)
        links = s.links || for(a <- sides, b <- sides, a < b, do: {a, b})
        connect(peers, names, links, shared)
        deadline = System.monotonic_time(:millisecond) + timeout

        runners =
          for {side, clients} <- s.nodes do
            {peer, _} = peers[side]
            local = %{s | clients: Keyword.take(s.clients, clients)}
            {pid, ref, pids} = call(peer, :ready, [local, beams, index, mode], deadline)
            {peer, pid, ref, pids}
          end

        all = Enum.reduce(runners, %{}, fn {_, _, _, pids}, acc -> Map.merge(acc, pids) end)
        {first, last} = Enum.split(runners, rem(index - 1, length(runners)))

        for {peer, pid, ref, _} <- last ++ first do
          :ok = call(peer, :release, [pid, ref, all], deadline)
        end

        outcomes =
          for {peer, pid, ref, _} <- runners,
              {name, value} <- call(peer, :read, [pid, ref], deadline),
              into: %{} do
            {name, normalize(value, names)}
          end

        {:ok, outcomes}
      end
    )
  catch
    {:incomplete, _} = result -> result
    :exit, :timeout -> {:incomplete, "timed out starting a distributed trial"}
    :exit, {:timeout, _} -> {:incomplete, "distributed peer timed out"}
  end

  defp boot(index, id, shared, auto) do
    paths = Enum.flat_map(Enum.reverse(:code.get_path()), &[~c"-pa", &1])
    never = if auto, do: [], else: [~c"-kernel", ~c"dist_auto_connect", ~c"never"]

    {:ok, peer, node} =
      NodeRestarts.start_peer(%{
        name: :"gla_diff_#{index}_#{id}",
        wait_boot: 30_000,
        host: ~c"127.0.0.1",
        longnames: true,
        args: [~c"+S", ~c"2:2", ~c"-connect_all", to_charlist(shared)] ++ never ++ paths
      })

    NodeRestarts.track(peer)
    {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir], 15_000)
    {peer, node}
  end

  defp connect(peers, names, links, shared) do
    for {left, right} <- links do
      {peer, _} = peers[left]
      {_, node} = peers[right]

      if :peer.call(peer, Node, :connect, [node]) != true,
        do: incomplete("could not connect peers")
    end

    if shared do
      for {_, {peer, _}} <- peers, do: :ok = :peer.call(peer, :global, :sync, [])
    end

    for {side, {peer, _}} <- peers do
      expected =
        for {x, y} <- links, side in [x, y], into: MapSet.new(), do: if(x == side, do: y, else: x)

      actual = MapSet.new(:peer.call(peer, Node, :list, []), &names[&1])
      if actual != expected, do: incomplete("wrong initial links on #{side}")
    end
  end

  defp call(peer, fun, args, deadline) do
    left = deadline - System.monotonic_time(:millisecond)
    if left <= 0, do: incomplete("distributed trial timed out")

    case :peer.call(peer, __MODULE__, fun, args, left) do
      {:incomplete, _} = result -> throw(result)
      value -> value
    end
  end

  # A local runner owns the monitors on its clients. Client pids do not
  # cross a distribution link until the application itself uses one.
  def ready(s, beams, index, mode) do
    caller = self()
    ref = make_ref()

    {pid, mon} =
      spawn_monitor(fn ->
        gate = fn pids ->
          send(caller, {ref, pids})

          receive do
            {^ref, :go, all} -> all
          end
        end

        result = Diff.trial(s, beams, index, mode, gate)

        receive do
          {^ref, :read, from} -> send(from, {ref, result})
        end
      end)

    receive do
      {^ref, pids} ->
        {pid, ref, pids}

      {:DOWN, ^mon, :process, _, reason} ->
        {:incomplete, "client setup failed: #{inspect(reason)}"}
    end
  end

  def release(pid, ref, all) do
    send(pid, {ref, :go, all})
    :ok
  end

  def read(pid, ref) do
    mon = Process.monitor(pid)
    send(pid, {ref, :read, self()})

    receive do
      {^ref, {:ok, results}} ->
        case GlaPlus.Node.take() do
          [] -> results
          _ -> {:incomplete, "node stops and starts are outside distributed trials"}
        end

      {^ref, {:incomplete, _} = failure} ->
        failure

      {:DOWN, ^mon, :process, _, reason} ->
        {:incomplete, "client runner exited: #{inspect(reason)}"}
    end
  end

  # A node can occur in a map key. Do not silently coalesce that key
  # with a literal that already has the scenario name.
  defp normalize(a, names) when is_atom(a), do: Map.get(names, a, a)
  defp normalize([h | t], names), do: [normalize(h, names) | normalize(t, names)]
  defp normalize(t, names) when is_tuple(t), do: List.to_tuple(normalize(Tuple.to_list(t), names))

  defp normalize(m, names) when is_map(m) do
    mapped = Map.new(normalize(:maps.to_list(m), names))
    if map_size(m) != map_size(mapped), do: incomplete("ambiguous node names in map keys")
    mapped
  end

  defp normalize(x, _), do: x

  defp incomplete(why), do: throw({:incomplete, why})
end
