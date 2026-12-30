defmodule GlaPlus.NodeRestarts do
  # (internal: nothing a user writes names it; what it does for them is
  # in the docs of GlaPlus.TwoNodes.run/5 and GlaPlus.ThreeNodes.run/3)
  @moduledoc false

  # The part of `GlaPlus.TwoNodes` and `GlaPlus.ThreeNodes` that waits for
  # the results, and stops and starts the nodes meanwhile: a process of a
  # node that calls `GlaPlus.Node.stop/1` or `start/1` is answered here.
  #
  # A node is stopped with `:peer.stop/1` (the node is halted) and started
  # again with `:peer.start/1` under its name; nothing is connected for
  # it. `restart: [b: :fun]` says what runs on the node when it has
  # started again, an entry for each start in their order: `fun` of the
  # module, given what the node's first process was given.
  #
  # The results are those of the first processes in the order of the
  # nodes, then those of the entries of `restart:`. A process whose node
  # was stopped before it had a result has `{:exit, :"$nodedown"}`, as in
  # the model; one of a node that was not started again `{:exit,
  # :"$unborn"}`.
  #
  # This is the machinery behind the `restart:` option of
  # `GlaPlus.TwoNodes.run/5` and `GlaPlus.ThreeNodes.run/3`; their users
  # do not call it.

  # how long the results are waited for, looking at them every so often
  @limit_ms 20_000
  @pause_ms 50

  # Validate before a peer starts any of the caller's code. A negative
  # retry count would move away from zero on every pass through loop/2.
  @spec wait_options!(keyword()) :: {non_neg_integer(), boolean()}
  def wait_options!(opts) do
    limit = Keyword.get(opts, :limit_ms, @limit_ms)
    where = Keyword.get(opts, :where, false)

    unless is_integer(limit) and limit >= 0,
      do: raise(ArgumentError, "limit_ms must be a non-negative integer")

    unless is_boolean(where), do: raise(ArgumentError, "where must be a boolean")
    {div(limit + @pause_ms - 1, @pause_ms), where}
  end

  @doc """
  `h`: `sides` (in order), `peer` (side to `{peer, node}`), `start` (a
  function that starts the node of a side again), `runner`, `mod`, `go`
  (side to the message that starts a runner), `await` (the sides whose
  first result is waited for), `pids` (side to the runner's process),
  `restart`, `names` (for `norm/2`). The second argument comes from
  `wait_options!/1`.
  """
  @spec await(map(), {non_neg_integer(), boolean()}) :: term()
  def await(h, {tries, where}) do
    h = Map.put(h, :where, where)

    slots =
      for(side <- h.sides, do: if(side in h.await, do: {:live, side}, else: :not_awaited)) ++
        for {side, fun} <- h.restart, do: {:unborn, side, fun}

    loop(Map.put(h, :slots, slots), tries)
  end

  @doc """
  Starts the nodes concurrently with `start` (which `track/1`s each one)
  and calls `fun` with the `{peer, node}` pairs in the order of `sides`.
  Stops every tracked node when `fun` returns or raises, or if any
  start fails.
  """
  @spec with_nodes([atom()], (atom() -> {pid(), node()}), ([{pid(), node()}] -> term())) ::
          term()
  def with_nodes(sides, start, fun) do
    # Draw the shared cookie once before starting the peers. Otherwise
    # their first calls can contend for the lock in cookie/0.
    cookie()
    # The stream monitor also drains its EXIT when the caller traps
    # exits. Awaiting individually linked tasks would leave one per node.
    boots =
      sides
      |> Task.async_stream(&boot(start, &1), max_concurrency: 3, timeout: :infinity)
      |> Enum.to_list()

    # :peer.start/1 leaves the controller running after its starter
    # returns. Collect every peer, including a sibling that finished
    # after another boot failed, before propagating the first failure.
    for {:ok, {_, peers}} <- boots, peer <- peers, do: track(peer)

    started =
      Enum.map(boots, fn
        {:ok, {{:ok, pair}, _}} -> pair
        {:ok, {{:error, kind, reason, stack}, _}} -> :erlang.raise(kind, reason, stack)
        {:exit, reason} -> exit(reason)
      end)

    fun.(started)
  after
    stop_all()
  end

  defp boot(start, side) do
    result =
      try do
        {:ok, start.(side)}
      catch
        kind, reason -> {:error, kind, reason, __STACKTRACE__}
      end

    {result, Process.delete(:gla_node_restarts) || []}
  end

  @doc """
  Starts a node of a test run with `:peer.start/1` and gives it the
  cookie of this VM's test nodes (`cookie/0`): `options` are those of
  `:peer.start/1`, the connection is `:standard_io` and `dist_args/0`
  are added to the arguments.

  The cookie is set through the standard input of the node
  (`:erlang.set_cookie/1` by `:peer.call/4`) and is in no command line,
  which other users of the machine could read. Until it is set the node
  has the cookie that any node of this user has without `-setcookie`
  (the file `.erlang.cookie` of the home directory, which only this user
  can read), and listens on this machine only.

  `epmd`, which tells the names and ports of the nodes of the machine
  (not their cookie), is started by the first distributed node if none
  runs: one that this starts listens on this machine only
  (`ERL_EPMD_ADDRESS`); one that runs already listens where it was told
  to, by default on every interface.
  """
  @spec start_peer(map()) :: {:ok, pid(), node()}
  def start_peer(options) do
    args = Map.get(options, :args, [])

    if Enum.any?(args, &(to_string(&1) == "-setcookie")),
      do: raise(ArgumentError, "a cookie in the arguments of a node can be read by other users")

    # (if this node is the one that starts epmd, epmd too listens on this
    # machine only; one that runs already is left as it is)
    env = [{~c"ERL_EPMD_ADDRESS", ~c"127.0.0.1"} | Map.get(options, :env, [])]

    # (:peer waits 15 s for a node to boot; on a loaded machine that is not
    # enough, and a caller's own wait_boot counts)
    {:ok, peer, node} =
      :peer.start(
        Map.merge(
          Map.put_new(options, :wait_boot, 60_000),
          %{connection: :standard_io, args: args ++ dist_args(), env: env}
        )
      )

    try do
      true = :peer.call(peer, :erlang, :set_cookie, [cookie()])
      {:ok, peer, node}
    catch
      kind, reason ->
        stack = __STACKTRACE__

        try do
          :peer.stop(peer)
        catch
          _, _ -> :ok
        end

        :erlang.raise(kind, reason, stack)
    end
  end

  @doc """
  The arguments of a node of a test run that say where it listens: on
  this machine only. (Its cookie is not an argument: `start_peer/1`.)
  """
  @spec dist_args() :: [charlist()]
  def dist_args, do: [~c"-kernel", ~c"inet_dist_use_interface", ~c"{127,0,0,1}"]

  @doc """
  The cookie of the nodes of the test runs of this VM, drawn when it is
  first asked for: the nodes of a run, one that is started again too,
  have the same.
  """
  @spec cookie() :: atom()
  def cookie do
    with nil <- :persistent_term.get(:gla_node_cookie, nil) do
      # (one at a time: two processes that ask first get one cookie)
      :global.trans(
        {:gla_node_cookie, self()},
        fn ->
          with nil <- :persistent_term.get(:gla_node_cookie, nil) do
            drawn = String.to_atom("gla" <> Base.encode16(:crypto.strong_rand_bytes(16)))
            :persistent_term.put(:gla_node_cookie, drawn)
            drawn
          end
        end,
        [node()]
      )
    end
  end

  @doc "Remembers a node that was started, for `stop_all/0`."
  @spec track(pid()) :: term()
  def track(peer),
    do: Process.put(:gla_node_restarts, [peer | Process.get(:gla_node_restarts, [])])

  @doc "Stops every node that was started by this process and is still there."
  @spec stop_all() :: :ok
  def stop_all do
    for peer <- Process.delete(:gla_node_restarts) || [] do
      try do
        :peer.stop(peer)
      catch
        _, _ -> :ok
      end
    end

    :ok
  end

  defp loop(h, tries) do
    h = serve(h)
    results = Enum.map(h.slots, &read(h, &1))

    cond do
      :none not in results ->
        GlaPlus.TwoNodes.norm(List.to_tuple(results), h.names)

      tries == 0 and h.where ->
        where = where(h)
        # (a process that finished while it was looked at was not waiting:
        # only a place read before the result was still missing counts)
        results = Enum.map(h.slots, &read(h, &1))
        waiting = for {{:live, side}, :none} <- Enum.zip(h.slots, results), do: side
        norm = GlaPlus.TwoNodes.norm(List.to_tuple(results), h.names)
        if waiting == [], do: norm, else: {:not_finished, norm, Map.take(where, waiting)}

      tries == 0 ->
        {:not_finished, GlaPlus.TwoNodes.norm(List.to_tuple(results), h.names)}

      true ->
        Process.sleep(@pause_ms)
        loop(h, tries - 1)
    end
  end

  defp read(_h, {:fixed, result}), do: result
  defp read(_h, :not_awaited), do: :not_awaited
  defp read(_h, {:unborn, _side, _fun}), do: {:exit, :"$unborn"}
  defp read(h, {:live, side}), do: result(h, side)

  defp result(h, side) do
    {peer, _} = h.peer[side]
    :peer.call(peer, h.runner, :result, [])
  end

  # where the awaited process of each node is: its frames, the innermost
  # first, without the runner's; [] if it has ended
  defp where(h) do
    for {:live, side} <- h.slots, into: %{} do
      {peer, _} = h.peer[side]

      frames =
        case :peer.call(peer, :erlang, :process_info, [h.pids[side], :current_stacktrace]) do
          {:current_stacktrace, stack} ->
            # A node can have its backtrace depth set to zero. A live
            # process can also have only the runner's frame.
            visible =
              for {mod, fun, arity, at} <- stack,
                  mod != h.runner,
                  do: {mod, fun, arity, at[:line]}

            case visible do
              [] -> :unavailable
              frames -> frames
            end

          :undefined ->
            []
        end

      {side, frames}
    end
  end

  # the requests of the processes of every node that is up, in turn
  defp serve(h) do
    Enum.reduce(h.sides, h, fn side, h ->
      case h.peer[side] do
        :down ->
          h

        {peer, _node} ->
          Enum.reduce(:peer.call(peer, GlaPlus.Node, :take, []), h, fn {from, op, node}, h ->
            target = Map.fetch!(h.names, node)
            if target == side, do: raise("a process of #{side} asks to #{op} its own node")
            h = if op == :stop, do: stop(h, target), else: start(h, target)
            :ok = :peer.call(peer, GlaPlus.Node, :answer, [from, :ok])
            h
          end)
      end
    end)
  end

  defp stop(h, side) do
    case h.peer[side] do
      :down ->
        h

      {peer, _node} ->
        # what a process of the node has returned is known; one that has
        # not ends with the node
        slots =
          Enum.map(h.slots, fn
            {:live, ^side} ->
              case result(h, side) do
                :none -> {:fixed, {:exit, :"$nodedown"}}
                result -> {:fixed, result}
              end

            slot ->
              slot
          end)

        :ok = :peer.stop(peer)
        %{h | slots: slots, peer: Map.put(h.peer, side, :down)}
    end
  end

  defp start(h, side) do
    case h.peer[side] do
      :down ->
        i =
          Enum.find_index(h.slots, &match?({:unborn, ^side, _}, &1)) ||
            raise "the node #{side} is started more often than restart: has entries for it"

        {:unborn, ^side, fun} = Enum.at(h.slots, i)
        {peer, _node} = started = h.start.(side)
        pid = :peer.call(peer, h.runner, :start, [h.mod, fun])
        :peer.call(peer, :erlang, :send, [pid, h.go[side]])

        %{
          h
          | slots: List.replace_at(h.slots, i, {:live, side}),
            peer: Map.put(h.peer, side, started),
            pids: Map.put(h.pids, side, pid)
        }

      _up ->
        h
    end
  end
end
