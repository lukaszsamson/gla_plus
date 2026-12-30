defmodule GlaPlus.ThreeNodes do
  @moduledoc """
  Three real nodes for a comparison with a three-node scenario: three
  `:peer` nodes a, b and c, a function of a module on each, given the
  pids of the two others in the order of the nodes.

  By default the nodes are started with `-connect_all false`: a node is connected
  to the nodes it was connected to and to no other, and `:global` does
  not disconnect anybody to keep partitions from overlapping. That is
  what the model has. By default every node is connected to every
  other before the functions start; `links:` says which links there
  are instead (`[{:a, :b}, {:b, :c}]`: a and c have none).

  `connect_all: true` starts the three nodes with OTP's shared
  `:global` namespace and waits for all three name servers to sync
  before running the functions. All three links must be present.

  `auto_connect: false` starts them with `-kernel dist_auto_connect
  never` as well: a link that is not there is not made by a send, a
  monitor or a link, only by `Node.connect/1`.

  Use it to compare what real nodes show with the outcomes of the model
  (`GlaPlus.Check.run/1` with a scenario of three nodes).

  The nodes are `:peer` nodes (part of `stdlib`) with long names on
  `127.0.0.1` and the code path of the calling VM. Their connection to
  the calling VM is `:standard_io`: the calling VM does not have to be
  distributed and is no fourth node of the cluster. They listen on
  `127.0.0.1` only and have a cookie drawn at random, which is in no
  command line, as those of `GlaPlus.TwoNodes`. They are stopped when `run/3` returns.
  `erl`, a resolving `127.0.0.1` and `epmd` are needed, as for
  `GlaPlus.TwoNodes`.

  ## Example

      dir = Path.join(System.tmp_dir!(), "gla_three_nodes_\#{System.unique_integer([:positive])}")
      :ok = GlaPlus.ThreeNodes.compile(dir, ["test/fixtures/three_nodes.ex"])

      {ra, rb, rc} =
        GlaPlus.ThreeNodes.run(dir, Fix.ThreeNodes, [:fun_a, :fun_b, :fun_c],
          links: [{:a, :b}, {:b, :c}],
          auto_connect: false
        )
  """

  @runner """
  defmodule GlaPlus.ThreeNodes.Runner do
    def start(mod, fun) do
      spawn(fn ->
        receive do
          {:go, others} ->
            result =
              try do
                {:ok, apply(mod, fun, others)}
              catch
                kind, reason -> {kind, reason}
              end

            :persistent_term.put(:gla_three_nodes_result, result)
            receive do: (:never -> :ok)
        end
      end)
    end

    def result, do: :persistent_term.get(:gla_three_nodes_result, :none)
  end
  """

  @sides [:a, :b, :c]
  @links [{:a, :b}, {:a, :c}, {:b, :c}]

  @doc """
  Writes the runner's modules and the modules of the Elixir `files` as
  .beam files to `dir` (created if needed), for the peers' code path.
  Pass the same `dir` to `run/3`. Returns `:ok`.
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
  Runs the three functions of `mod` (`funs`, for a, b and c), each with
  the pids of the two others, and returns the three results as a
  tuple, normalised (`GlaPlus.TwoNodes.norm/2`, the nodes' names as
  `:a`, `:b` and `:c`), or `{:not_finished, _}`.

  Options: `links:`, `connect_all:` and `auto_connect:` as above; `await:` the sides
  whose results are waited for (the others are `:not_awaited`: a
  process that is meant to end without one); `restart:` what runs on a
  node that a process stops and starts again (`GlaPlus.Node`), an entry
  for each start, as in `[b: :fun]`: its results follow the three (as
  with `GlaPlus.TwoNodes.run/5`).

  `limit_ms:` a non-negative integer. The default allows 20,000 ms
  of pauses, plus the time spent calling the nodes. Zero polls once.

  `where: true`: a run that is not finished is `{:not_finished, results,
  where}`, with `where` a map from the side (`:a`, `:b`, `:c`) of each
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

  Each function has arity 2 and is given the pids of the two other
  processes. `dir` is the directory given to `compile/2`. Raises if the
  nodes do not have the links asked for.
  """
  @spec run(Path.t(), module(), [atom(), ...], keyword()) :: term()
  def run(dir, mod, [_, _, _] = funs, opts \\ []) do
    wait = GlaPlus.NodeRestarts.wait_options!(opts)

    auto = Keyword.get(opts, :auto_connect, true)
    links = Keyword.get(opts, :links, @links)
    all = Keyword.get(opts, :connect_all, false)

    if all do
      pairs = MapSet.new(links, fn {a, b} -> if a < b, do: {a, b}, else: {b, a} end)

      unless auto and MapSet.equal?(pairs, MapSet.new(@links)) do
        raise ArgumentError, "connect_all: true requires all three links and auto_connect: true"
      end
    end

    await = Keyword.get(opts, :await, @sides)
    # (the VM's process id too: two VMs that run this at the same time
    # count their unique integers from the same start, and a name that is
    # taken fails the peer's boot)
    id = "#{System.pid()}_#{System.unique_integer([:positive])}"

    # (the nodes are started inside the cleanup: if one does not start,
    # the ones before it are stopped)
    GlaPlus.NodeRestarts.with_nodes(@sides, &peer(dir, auto, all, id, &1), fn started ->
      peer = Map.new(Enum.zip(@sides, started))
      names = Map.new(Enum.zip(Enum.map(started, &elem(&1, 1)), @sides))

      expected =
        for side <- @sides do
          Enum.sort(for {x, y} <- links, side in [x, y], do: if(x == side, do: y, else: x))
        end

      # (while a mesh forms, :global can take a connection for an overlap and
      # end it; the functions have not started, so the links are made again)
      linked =
        Enum.reduce_while(1..5, nil, fn try, _ ->
          for {x, y} <- links do
            {px, _} = peer[x]
            {_, ny} = peer[y]
            true = :peer.call(px, Node, :connect, [ny])
          end

          if all do
            for {p, _} <- started, do: :ok = :peer.call(p, :global, :sync, [])
          end

          linked =
            for side <- @sides do
              {p, _} = peer[side]
              :peer.call(p, :erlang, :nodes, []) |> Enum.map(&names[&1]) |> Enum.sort()
            end

          cond do
            linked == expected ->
              {:halt, linked}

            try == 5 ->
              {:halt, linked}

            true ->
              Process.sleep(200)
              {:cont, linked}
          end
        end)

      if linked != expected,
        do: raise("the nodes have the links #{inspect(linked)}, not #{inspect(expected)}")

      pids =
        for {side, fun} <- Enum.zip(@sides, funs), into: %{} do
          {p, _} = peer[side]
          {side, :peer.call(p, GlaPlus.ThreeNodes.Runner, :start, [mod, fun])}
        end

      go =
        for side <- @sides, into: %{} do
          {side, {:go, for(other <- @sides, other != side, do: pids[other])}}
        end

      for side <- @sides do
        {p, _} = peer[side]
        :peer.call(p, :erlang, :send, [pids[side], go[side]])
      end

      GlaPlus.NodeRestarts.await(
        %{
          sides: @sides,
          peer: peer,
          start: &peer(dir, auto, all, id, &1),
          runner: GlaPlus.ThreeNodes.Runner,
          mod: mod,
          go: go,
          pids: pids,
          await: await,
          restart: Keyword.get(opts, :restart, []),
          names: names
        },
        wait
      )
    end)
  end

  defp peer(dir, auto, all, id, side) do
    paths = Enum.flat_map([dir | :code.get_path()], &[~c"-pa", to_charlist(&1)])
    never = if auto, do: [], else: [~c"-kernel", ~c"dist_auto_connect", ~c"never"]

    {:ok, peer, node} =
      GlaPlus.NodeRestarts.start_peer(%{
        name: :"gla_#{side}#{id}",
        host: ~c"127.0.0.1",
        longnames: true,
        args: paths ++ [~c"-connect_all", to_charlist(all)] ++ never
      })

    GlaPlus.NodeRestarts.track(peer)
    {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
    {peer, node}
  end
end
