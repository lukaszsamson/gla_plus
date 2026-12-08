# Step 111, item 1: the node b of step 101 halts and starts again twice
# (test/step111_group_laws_test.exs). The clients are step 101's
# (Fix.GroupNodeRestart.client/3), with one step more that returns pids
# instead of names, for a law about who is alive.
defmodule Fix.GroupTwoHalts do
  @compile {:no_warn_undefined, [Fix.GroupNodeRestart, Fix.GroupNodeRestartSteps]}
  @shard :g_replica_0

  # The steps of step 101's client, and
  #
  #   :holders   the pids that the shard of this node holds anything
  #              for: the members of "room", the owner of "k" (if any)
  #              and every claim of "k", as `{:holders, pids}`
  def client(me, clients, steps) do
    Enum.flat_map(steps, fn
      :holders -> [{:holders, holders()}]
      step -> Fix.GroupNodeRestart.client(me, clients, [step])
    end)
  end

  defp holders do
    send(Process.whereis(@shard), {:fix_ask, self(), :all})
    {members, owner, _count, claims} = receive do: ({:fix_answer, :all, all} -> all)
    members ++ if(owner, do: [owner | claims], else: claims)
  end

  # The moments of the clients, from the first moment (one clock for
  # all; a client of a node that has started again begins at the start).
  # The shards are formed as in step 101 (`:pair`): a's at 0, b's at 100
  # with the link a - b there.
  #
  #   b (the first incarnation) joins "room" and registers "k" at 1000
  #     (its time is 2)
  #   a stops b at 2000, starts it at 3000, makes the link at 3500
  #   b2 starts its shard at 3000 (time 3), joins "room" and registers
  #     "k" at 4000
  #   a reads at 4500: b2 is the member and "k" is b2's (what the second
  #     incarnation did reached a)
  #   a stops b at 5000, starts it at 6000, makes the link at 6500
  #   b3 starts its shard at 6000 (time 5) and reads at 7600
  #   a reads at 7500; both say whom they hold anything for (pids)
  def steps do
    t = &Fix.GroupNodeRestartSteps.timeline/2

    a =
      t.(
        [
          {0, {:start, 1, 1}},
          {2000, {:stop, :b}},
          {3000, {:start_node, :b}},
          {3500, {:heal, :b}},
          {4500, :read},
          {5000, {:stop, :b}},
          {6000, {:start_node, :b}},
          {6500, {:heal, :b}},
          {7500, :read},
          {7500, :holders}
        ],
        0
      )

    b = t.([{100, {:start, 2, 1}}, {1000, {:join, "room"}}, {1000, {:register, "k"}}], 0)

    b2 =
      t.([{3000, {:start, 3, 1}}, {4000, {:join, "room"}}, {4000, {:register, "k"}}], 3000)

    b3 = t.([{6000, {:start, 5, 1}}, {7600, :read}, {7600, :holders}], 6000)
    {a, b, b2, b3}
  end
end

defmodule Fix.GroupTwoHaltsProps do
  # what a shard has: these members of "room" (and their count), and "k"
  # is `owner`'s, with that claim only
  defp has(members, owner),
    do: {members, length(members), owner, if(owner, do: [owner], else: [])}

  def answers(view),
    do: {view.result[:acl], view.result[:bcl], view.result[:bcl2], view.result[:bcl3]}

  # The pids of the last `:holders` step of a client (for
  # `GlaPlus.Laws.holders_alive/2`); nothing for a client that did not
  # end with one.
  def holders(view, client) do
    case Map.get(view.result, client) do
      {:ok, answers} ->
        case List.last(answers) do
          {:holders, pids} -> pids
          _ -> []
        end

      _ ->
        []
    end
  end

  # The one outcome: a has b2's member and registration of "k" while b2
  # is up (so what the second incarnation did reached a), and after the
  # second halt nobody is a member or has "k" on a, nor on b3 (the
  # `:holders` steps answer no pid on either).
  def expected do
    {{:ok, [has([:b2], :b2), has([], nil), {:holders, []}]}, {:ok, [:ok, :ok]}, {:ok, [:ok, :ok]},
     {:ok, [has([], nil), {:holders, []}]}}
  end

  def outcome(view), do: answers(view) == expected()
end
