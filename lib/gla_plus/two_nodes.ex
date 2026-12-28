defmodule GlaPlus.TwoNodes do
  @moduledoc """
  Two real nodes for a comparison with a two-node scenario: two `:peer`
  nodes that are connected and whose `:global` is in sync, a function
  of a module on each, given the pid of the other.

  It runs the code of a scenario on real nodes, so that what the nodes
  show can be compared with the outcomes of the model
  (`GlaPlus.Check.run/1` with a scenario of two nodes): whatever the
  nodes return has to be one of the model's terminals.

  ## How the nodes are started

  Each node is a `:peer` (part of `stdlib`) started with long names on
  host `127.0.0.1` and the code path of the calling VM, and with
  `:standard_io` as the connection: the calling VM does not have to be
  distributed and is no third node of the cluster. Each listens on
  `127.0.0.1` only (`-kernel inet_dist_use_interface`), and has a
  cookie that is drawn at random once for the calling VM and given to
  the node over that connection: it is in no command line. Elixir is
  started on each. The harness connects the two
  with `Node.connect/1` and syncs `:global` before the functions run.
  The nodes are stopped when `run/5` returns.

  `auto_connect: false` starts them with `-kernel dist_auto_connect
  never`, as the option of that name of a scenario and of
  `GlaPlus.ThreeNodes`: once the link is gone, a send, a monitor or a
  link does not make it again, only `Node.connect/1`.

  ## Requirements

  An `erl` that `:peer` can find, a `127.0.0.1` that resolves, and
  `epmd` (the nodes are distributed among themselves). The modules to
  run are compiled to .beam files with `compile/2` first; they must
  need nothing that is not on the code path of the calling VM.

  ## Example

      dir = Path.join(System.tmp_dir!(), "gla_two_nodes_\#{System.unique_integer([:positive])}")
      :ok = GlaPlus.TwoNodes.compile(dir, ["test/fixtures/plan.ex"])
      result = GlaPlus.TwoNodes.run(dir, Fix.Plan, :node_client, :node_worker)
      File.rm_rf!(dir)

  `Fix.Plan.node_client/1` runs on the first node and is given the pid
  of `node_worker/1` on the other. `result` is `{left, right}`.
  """

  @runner """
  defmodule GlaPlus.TwoNodes.Runner do
    def start(mod, fun) do
      spawn(fn ->
        receive do
          {:go, other} ->
            result =
              try do
                {:ok, apply(mod, fun, [other])}
              catch
                kind, reason -> {kind, reason}
              end

            :persistent_term.put(:gla_two_nodes_result, result)
            receive do: (:never -> :ok)
        end
      end)
    end

    def result, do: :persistent_term.get(:gla_two_nodes_result, :none)
  end
  """

  @doc """
  Writes the runner's modules and the modules of the Elixir `files` as
  .beam files to `dir` (created if needed), for the peers' code path.
  Pass the same `dir` to `run/5`. Returns `:ok`.
  """
  @spec compile(Path.t(), [Path.t()]) :: :ok
  def compile(dir, files) do
    File.mkdir_p!(dir)
    Code.put_compiler_option(:ignore_module_conflict, true)

    for {mod, bin} <- Code.compile_string(@runner) ++ Enum.flat_map(files, &Code.compile_file/1),
        do: File.write!(Path.join(dir, "#{mod}.beam"), bin)

    :ok
  end

  @doc """
  Runs `mod.left(right_pid)` on one node and `mod.right(left_pid)` on the
  other (the functions' names are given) and returns the two results as
  `{left, right}`, normalised (`norm/2`), or `{:not_finished, _}`.

  `auto_connect: false`: as above (default `true`).

  `restart: [right: :fun]`: what runs on a node that a process stops
  and starts again (`GlaPlus.Node`), an entry for each start; its
  results follow the two. A node is stopped with `:peer.stop/1` and
  started again under its name, with nothing connected for it; the
  function is given what the node's first function was given. A
  function whose node was stopped before it had a result has `{:exit,
  :"$nodedown"}`, as in the model; one of a node that was not started
  again `{:exit, :"$unborn"}`.

  `limit_ms:` a non-negative integer. The default allows 20,000 ms
  of pauses, plus the time spent calling the nodes. Zero polls once.

  `where: true`: a run that is not finished is `{:not_finished, results,
  where}`, with `where` a map from the side (`:left`, `:right`) of each
  process that has no result to where it was when the harness gave up:
  its stack frames `{module, function, arity, line}`, the innermost
  first, at most as many as the node keeps (8), without those of the
  harness. A process in a call to a server has the frames of `:gen` and
  `:gen_server` before its own; a function that made the call as its
  last act (`:global.sync/0`) has no frame. `[]` means the process ended
  without a result. `:unavailable` means the process was still alive
  but had no visible frames. `line` is `nil` where the module has
  no line numbers. It is one look: a process that is still running is
  shown where it happened to be.

  `dir` is the directory given to `compile/2`; `mod` the module that
  has the two functions, each of arity 1. A function that raises, exits
  or throws has `{kind, reason}` as its result instead of `{:ok, value}`.
  """
  @spec run(Path.t(), module(), atom(), atom(), keyword()) :: term()
  def run(dir, mod, left, right, opts \\ []) do
    wait = GlaPlus.NodeRestarts.wait_options!(opts)

    # (the VM's process id too: two VMs that run this at the same time
    # count their unique integers from the same start, and a name that is
    # taken fails the peer's boot)
    id = "#{System.pid()}_#{System.unique_integer([:positive])}"
    auto = Keyword.get(opts, :auto_connect, true)

    # (the nodes are started inside the cleanup: if the second does not
    # start, the first is stopped)
    GlaPlus.NodeRestarts.with_nodes([:left, :right], &peer(dir, auto, id, &1), fn started ->
      [{pl, nl}, {pr, nr}] = started
      names = %{nl => :left, nr => :right}

      true = :peer.call(pl, Node, :connect, [nr])
      :ok = :peer.call(pl, :global, :sync, [])
      :ok = :peer.call(pr, :global, :sync, [])
      a = :peer.call(pl, GlaPlus.TwoNodes.Runner, :start, [mod, left])
      b = :peer.call(pr, GlaPlus.TwoNodes.Runner, :start, [mod, right])
      :peer.call(pl, :erlang, :send, [a, {:go, b}])
      :peer.call(pr, :erlang, :send, [b, {:go, a}])

      GlaPlus.NodeRestarts.await(
        %{
          sides: [:left, :right],
          peer: Map.new(Enum.zip([:left, :right], started)),
          start: &peer(dir, auto, id, &1),
          runner: GlaPlus.TwoNodes.Runner,
          mod: mod,
          go: %{left: {:go, b}, right: {:go, a}},
          pids: %{left: a, right: b},
          await: [:left, :right],
          restart: Keyword.get(opts, :restart, []),
          names: names
        },
        wait
      )
    end)
  end

  defp peer(dir, auto, id, side) do
    never = if auto, do: [], else: [~c"-kernel", ~c"dist_auto_connect", ~c"never"]
    paths = Enum.flat_map([dir | :code.get_path()], &[~c"-pa", to_charlist(&1)])

    {:ok, peer, node} =
      GlaPlus.NodeRestarts.start_peer(%{
        name: :"gla_#{side}#{id}",
        host: ~c"127.0.0.1",
        longnames: true,
        args: paths ++ never
      })

    GlaPlus.NodeRestarts.track(peer)
    {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
    {peer, node}
  end

  @doc """
  Node names as the model has them (`names`: the real node's name to the
  model's). A pid is numbered by where it first appears in the result,
  on both sides ({:pid, 1}, {:pid, 2}, ...): which pids are the same one
  and which differ is compared, not who they are. Tuples, lists (improper
  ones too) and maps (structs too, keys and values) are gone through; a
  map's entries in the map's own order.
  """
  @spec norm(term(), %{optional(atom()) => atom()}) :: term()
  def norm(term, names \\ %{}) do
    {out, _} = norm(term, names, %{})
    out
  end

  defp norm(term, names, seen) do
    case term do
      a when is_atom(a) ->
        {Map.get(names, a, a), seen}

      p when is_pid(p) ->
        number(p, seen)

      {:pid, name} when is_binary(name) ->
        number(name, seen)

      # (a map, a struct among them: keys and values, in the map's order)
      %{} = map ->
        {pairs, seen} = norm(Map.to_list(map), names, seen)
        {Map.new(pairs), seen}

      t when is_tuple(t) ->
        {l, seen} = norm(Tuple.to_list(t), names, seen)
        {List.to_tuple(l), seen}

      [h | t] ->
        {h, seen} = norm(h, names, seen)
        {t, seen} = norm(t, names, seen)
        {[h | t], seen}

      other ->
        {other, seen}
    end
  end

  defp number(pid, seen) do
    seen = Map.put_new(seen, pid, map_size(seen) + 1)
    {{:pid, seen[pid]}, seen}
  end
end
