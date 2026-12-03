defmodule GlaPlus.ThreeNodes do
  @moduledoc """
  Three real nodes for a comparison with a three-node scenario: three
  `:peer` nodes a, b and c, a function of a module on each, given the
  pids of the two others in the order of the nodes.

  The nodes are started with `-connect_all false`: a node is connected
  to the nodes it was connected to and to no other, and `:global` does
  not disconnect anybody to keep partitions from overlapping. That is
  what the model has. By default every node is connected to every
  other before the functions start; `links:` says which links there
  are instead (`[{:a, :b}, {:b, :c}]`: a and c have none).

  `auto_connect: false` starts them with `-kernel dist_auto_connect
  never` as well: a link that is not there is not made by a send, a
  monitor or a link, only by `Node.connect/1`.

  (The nodes are started with their output as the connection, so that
  the test's own node is no fourth node of the cluster.)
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

  @doc "Writes the runner's and the files' modules as .beam files to `dir`, for the peers' code path."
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

  Options: `links:` and `auto_connect:` as above; `await:` the sides
  whose results are waited for (the others are `:not_awaited`: a
  process that is meant to end without one).
  """
  def run(dir, mod, [_, _, _] = funs, opts \\ []) do
    auto = Keyword.get(opts, :auto_connect, true)
    links = Keyword.get(opts, :links, [{:a, :b}, {:a, :c}, {:b, :c}])
    await = Keyword.get(opts, :await, @sides)
    started = peers(dir, auto)
    peer = Map.new(Enum.zip(@sides, started))
    names = Map.new(Enum.zip(Enum.map(started, &elem(&1, 1)), @sides))

    try do
      for {x, y} <- links do
        {px, _} = peer[x]
        {_, ny} = peer[y]
        true = :peer.call(px, Node, :connect, [ny])
      end

      linked =
        for side <- @sides do
          {p, _} = peer[side]
          :peer.call(p, :erlang, :nodes, []) |> Enum.map(&names[&1]) |> Enum.sort()
        end

      expected =
        for side <- @sides do
          Enum.sort(for {x, y} <- links, side in [x, y], do: if(x == side, do: y, else: x))
        end

      if linked != expected,
        do: raise("the nodes have the links #{inspect(linked)}, not #{inspect(expected)}")

      pids =
        for {side, fun} <- Enum.zip(@sides, funs), into: %{} do
          {p, _} = peer[side]
          {side, :peer.call(p, GlaPlus.ThreeNodes.Runner, :start, [mod, fun])}
        end

      for side <- @sides do
        {p, _} = peer[side]
        others = for other <- @sides, other != side, do: pids[other]
        :peer.call(p, :erlang, :send, [pids[side], {:go, others}])
      end

      await(peer, await, names, 400)
    after
      for {p, _} <- started do
        try do
          :peer.stop(p)
        catch
          _, _ -> :ok
        end
      end
    end
  end

  defp peers(dir, auto) do
    paths = Enum.flat_map([dir | :code.get_path()], &[~c"-pa", to_charlist(&1)])
    id = System.unique_integer([:positive])
    never = if auto, do: [], else: [~c"-kernel", ~c"dist_auto_connect", ~c"never"]

    for side <- @sides do
      {:ok, peer, node} =
        :peer.start(%{
          name: :"gla_#{side}#{id}",
          host: ~c"127.0.0.1",
          longnames: true,
          connection: :standard_io,
          args:
            paths ++ [~c"-setcookie", ~c"gla_three_nodes", ~c"-connect_all", ~c"false"] ++ never
        })

      {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
      {peer, node}
    end
  end

  defp await(peer, await, names, tries) do
    results =
      for side <- @sides do
        {p, _} = peer[side]

        if side in await,
          do: :peer.call(p, GlaPlus.ThreeNodes.Runner, :result, []),
          else: :not_awaited
      end

    cond do
      :none not in results -> GlaPlus.TwoNodes.norm(List.to_tuple(results), names)
      tries == 0 -> {:not_finished, GlaPlus.TwoNodes.norm(List.to_tuple(results), names)}
      true -> Process.sleep(50) && await(peer, await, names, tries - 1)
    end
  end
end
