defmodule GlaPlus.Fuzz.TwoNode do
  @moduledoc """
  Generated programs for two nodes, run on two real `:peer` nodes and in
  the model.

  A program is one script of steps. A step belongs to one side, which
  does one thing with `:pg`, `:global` names or `:global` locks, or
  starts or kills a process of its own that is a member of a group, and
  notes what it got; the sides take turns by a message, so the order of
  what the clients do is the script's. What is not in the script's
  hands is what the BEAM does behind it: how far a `:pg` join has got
  on the other node, when a name server hears of a lost connection.

  A partition is a step of both sides: the left one disconnects, does
  its part, connects again and waits for `:global.sync/0`; the right
  one sees the `:noconnection` of its monitor and does its part. The
  right side's part can be before or after the reconnection: both are
  runs of the model.

  What two real nodes show has to be one of the model's outcomes; where
  the model has one outcome, that is equality.
  """
  alias GlaPlus.Check

  @groups [:g1, :g2]
  @names [:n1, :n2]

  @doc "A script: a list of `{:left | :right, op}` and `{:partition, left_ops, right_ops}`."
  def script(steps, partitions) do
    {out, _} =
      Enum.reduce(1..steps, {[], %{left: MapSet.new(), right: MapSet.new()}}, fn k,
                                                                                 {acc, joined} ->
        if partitions > 0 and k == div(steps, 2) + 1 do
          {l, joined} = ops(:left, 1 + :rand.uniform(2) - 1, joined, true)
          {r, joined} = ops(:right, 1 + :rand.uniform(2) - 1, joined, true)
          {[{:partition, l, r} | acc], joined}
        else
          side = Enum.random([:left, :right])
          {[op], joined} = ops(side, 1, joined, false)
          {[{side, op} | acc], joined}
        end
      end)

    Enum.reverse(out)
  end

  defp ops(side, n, joined, apart?) do
    Enum.map_reduce(1..n, joined, fn _, joined ->
      op = op(joined[side], apart?)

      joined =
        case op do
          {:pg_join, g} -> Map.update!(joined, side, &MapSet.put(&1, g))
          {:pg_leave, g} -> Map.update!(joined, side, &MapSet.delete(&1, g))
          _ -> joined
        end

      {op, joined}
    end)
  end

  # (a second join of a process to a group is not in the model: a group
  # is joined only when it is not)
  defp op(mine, apart?) do
    g = Enum.random(@groups)
    n = Enum.random(@names)
    # (a lock asked of the other node while apart reconnects: left to
    # the scenarios written by hand)
    nodes = if apart?, do: :here, else: Enum.random([:here, :both])

    Enum.random(
      [
        if(g in mine, do: {:pg_leave, g}, else: {:pg_join, g}),
        {:pg_leave, g},
        {:pg_local, g},
        {:pg_members, g},
        :pg_groups,
        {:gn_reg, n},
        {:gn_reg, n},
        {:gn_unreg, n},
        {:gn_where, n},
        :gn_names,
        {:lock, nodes},
        {:unlock, nodes},
        :conflicts,
        {:helper_join, g},
        :helper_kill,
        {:pg_count, g}
      ]
      |> Enum.reject(&(&1 == {:pg_join, g} and g in mine))
    )
  end

  defp code(op) do
    case op do
      {:pg_join, g} ->
        ":pg.join(:sc, #{inspect(g)}, self())"

      {:pg_leave, g} ->
        ":pg.leave(:sc, #{inspect(g)}, self())"

      {:pg_local, g} ->
        "length(:pg.get_local_members(:sc, #{inspect(g)}))"

      {:pg_members, g} ->
        "members(#{inspect(g)})"

      :pg_groups ->
        "Enum.sort(:pg.which_groups(:sc))"

      {:gn_reg, n} ->
        ":global.register_name(#{inspect(n)}, self(), &:global.random_notify_name/3)"

      {:gn_unreg, n} ->
        ":global.unregister_name(#{inspect(n)})"

      {:gn_where, n} ->
        "where(#{inspect(n)})"

      :gn_names ->
        "Enum.sort(:global.registered_names())"

      {:lock, nodes} ->
        ":global.set_lock({:r1, self()}, #{nodes(nodes)}, 0)"

      {:unlock, nodes} ->
        ":global.del_lock({:r1, self()}, #{nodes(nodes)})"

      :conflicts ->
        "conflicts()"

      {:helper_join, g} ->
        "helper_join(#{inspect(g)})"

      :helper_kill ->
        "helper_kill()"

      {:pg_count, g} ->
        "length(:pg.get_members(:sc, #{inspect(g)}))"
    end
  end

  defp nodes(:here), do: "[node()]"
  defp nodes(:both), do: "[node(), node(other)]"

  @doc "The module of a script: `left/1` and `right/1`, each given the pid of the other side."
  def source(mod, script) do
    """
    defmodule #{inspect(mod)} do
      def left(other) do
        {:ok, _} = :pg.start_link(:sc)
        receive do: (:ready -> :ok)
        log = []
    #{body(:left, script)}
        Enum.reverse(log)
      end

      def right(other) do
        {:ok, _} = :pg.start_link(:sc)
        ref = Process.monitor(other)
        send(other, :ready)
        log = []
    #{body(:right, script)}
        _ = ref
        Enum.reverse(log)
      end

      def members(g), do: Enum.sort(Enum.map(:pg.get_members(:sc, g), &(&1 == self())))

      def where(n) do
        case :global.whereis_name(n) do
          :undefined -> :undefined
          pid when pid == self() -> :mine
          _ -> :theirs
        end
      end

      # A process of this side's that is made a member, and killed: the
      # scope hears of the death some time after it.
      def helper_join(g) do
        helper = spawn(fn -> receive do: (:never -> :ok) end)
        Process.put(:helper, helper)
        :pg.join(:sc, g, helper)
      end

      def helper_kill do
        case Process.get(:helper) do
          nil -> :none
          helper -> Process.exit(helper, :kill)
        end
      end

      def conflicts do
        receive do
          {:global_name_conflict, n} -> [n | conflicts()]
        after
          0 -> []
        end
      end
    end
    """
  end

  # Who holds the turn before step k: the side of the step before (the
  # left one after a partition, and at the start).
  defp body(side, script) do
    script
    |> Enum.with_index(1)
    |> Enum.map_reduce(:left, fn {step, k}, holder ->
      actor =
        case step do
          {:partition, _, _} -> :left
          {s, _} -> s
        end

      pass =
        cond do
          holder == actor -> ""
          holder == side -> "    send(other, {:turn, #{k}})\n"
          true -> "    receive do: ({:turn, #{k}} -> :ok)\n"
        end

      act =
        case {step, side} do
          {{:partition, l, _}, :left} ->
            "    true = Node.disconnect(node(other))\n" <>
              notes(l) <>
              "    true = Node.connect(node(other))\n    :ok = :global.sync()\n"

          {{:partition, _, r}, :right} ->
            "    receive do: ({:DOWN, ^ref, :process, _, :noconnection} -> :ok)\n" <> notes(r)

          {{^side, op}, _} ->
            notes([op])

          _ ->
            ""
        end

      {pass <> act, actor}
    end)
    |> then(fn {lines, holder} ->
      # the side that did the last step tells the other that it is over
      fin =
        if holder == side,
          do: "    send(other, :over)\n",
          else: "    receive do: (:over -> :ok)\n"

      Enum.join(lines) <> fin
    end)
  end

  defp notes(ops), do: Enum.map_join(ops, &"    log = [#{code(&1)} | log]\n")

  @doc "What the model has for a script's module (compiled from `file`): the result of `Check.run/1`."
  def model(name, mod, file, opts \\ %{}) do
    Check.run(
      Map.merge(
        %{
          name: name,
          files: [file],
          nodes: [left: [:alice], right: [:bob]],
          clients: [alice: {mod, :left, [{:pid, :bob}]}, bob: {mod, :right, [{:pid, :alice}]}],
          keep_alive: [:alice, :bob],
          checks: [:one_outcome],
          bounds: %{max_mailbox: 6, max_spawns: 6},
          timeout: 240
        },
        opts
      )
    )
  end
end
