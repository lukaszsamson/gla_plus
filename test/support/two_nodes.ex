defmodule GlaPlus.TwoNodes do
  @moduledoc """
  Two real nodes for a comparison with a two-node scenario: two `:peer`
  nodes that are connected and whose `:global` is in sync, a function
  of a module on each, given the pid of the other.

  (The nodes are started with their output as the connection, so that
  the test's own node is no third node of the cluster.)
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

  @doc "Writes the runner's and the files' modules as .beam files to `dir`, for the peers' code path."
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

  `restart: [right: :fun]`: what runs on a node that a process stops
  and starts again (`GlaPlus.Node`), an entry for each start; its
  results follow the two (see `GlaPlus.NodeRestarts`).
  """
  def run(dir, mod, left, right, opts \\ []) do
    id = System.unique_integer([:positive])
    [{pl, nl}, {pr, nr}] = started = for side <- [:left, :right], do: peer(dir, id, side)
    names = %{nl => :left, nr => :right}

    try do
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
          start: &peer(dir, id, &1),
          runner: GlaPlus.TwoNodes.Runner,
          mod: mod,
          go: %{left: {:go, b}, right: {:go, a}},
          await: [:left, :right],
          restart: Keyword.get(opts, :restart, []),
          names: names
        },
        400
      )
    after
      GlaPlus.NodeRestarts.stop_all()
    end
  end

  defp peer(dir, id, side) do
    paths = Enum.flat_map([dir | :code.get_path()], &[~c"-pa", to_charlist(&1)])

    {:ok, peer, node} =
      :peer.start(%{
        name: :"gla_#{side}#{id}",
        host: ~c"127.0.0.1",
        longnames: true,
        connection: :standard_io,
        args: paths ++ [~c"-setcookie", ~c"gla_two_nodes"]
      })

    GlaPlus.NodeRestarts.track(peer)
    {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
    {peer, node}
  end

  @doc """
  Node names as the model has them (`names`: the real node's name to the
  model's). A pid is numbered by where it first appears in the result,
  on both sides ({:pid, 1}, {:pid, 2}, ...): which pids are the same one
  and which differ is compared, not who they are.
  """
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
