# Step 125, item 2: the messages with which a shard answers a probe are
# refused by a busy link, and only what is sent again brings the nodes
# together (test/step125_group_repair_paths_test.exs). Two nodes, each
# with Data as a process of its own and two shards, as in step 109's
# scenarios of issue 33 (Fix.GroupDataServer, Fix.GroupProcShard).
defmodule Fix.GroupLostHello do
  alias Group.Replica
  alias Group.Replica.Data
  @compile {:no_warn_undefined, [Replica, Data, Fix.GroupDataProc, Fix.GroupIssue33]}
  @shard :g_replica_0

  # `:erlang.send_nosuspend(dest, msg, [:noconnect])`: `false` and nothing
  # sent when the link is busy, which it is for the next `:fix_busy`
  # sends of the shard that was told so ({:busy, n} below). What a shard
  # sent or was refused since it was told to note it is in its process
  # dictionary.
  def send_nosuspend({_name, node} = dest, msg, _opts) do
    busy = Process.get(:fix_busy, 0)

    cond do
      not :lists.member(node, Node.list()) ->
        false

      busy > 0 ->
        Process.put(:fix_busy, busy - 1)
        note({:refused, kind(msg)})
        false

      true ->
        note(kind(msg))
        send(dest, msg)
        true
    end
  end

  defp note(what) do
    case Process.get(:fix_notes) do
      nil -> :ok
      notes -> Process.put(:fix_notes, notes ++ [what])
    end
  end

  defp kind({:peer_connect, _, _, _, epoch, _, _}), do: {:probe, epoch}
  defp kind({:peer_connect_ack, _, _, _, epoch, ready?}), do: {:ack, epoch, ready?}
  defp kind({:replica_hello, _, _, _, _, _, _, _}), do: :hello
  defp kind({:replica_hello_request, _, _}), do: :hello_request
  defp kind({:replica_heartbeat, _, _, _, _, _, _}), do: :heartbeat
  defp kind({:group_replica_frame, _node, frame}), do: elem(frame, 0)
  defp kind(_other), do: :other

  # replica.ex:3596, the next turn of the anti-entropy timer: the code's
  # own, for as many turns as the shard was started with. After them the
  # timer is not started, so a run ends and no bound cuts it.
  def schedule_anti_entropy(state) do
    ref = make_ref()
    turns = Process.get(:fix_turns, 0)

    if turns > 0 do
      Process.put(:fix_turns, turns - 1)

      Process.send_after(
        self(),
        {:group_replica_anti_entropy, ref},
        state.replicated_anti_entropy_interval
      )
    end

    %{state | anti_entropy_ref: ref}
  end

  # issue 33's stubs, with Data a process and two shards (step 109)
  def stubs do
    Fix.GroupIssue33.stubs()
    |> Fix.GroupDataProc.stubs()
    |> Fix.GroupDataProc.two_shards()
    |> Map.put({:erlang, :send_nosuspend, 3}, {__MODULE__, :send_nosuspend})
    |> Map.put({Replica, :schedule_anti_entropy, 1}, {__MODULE__, :schedule_anti_entropy})
  end

  # A client: `steps` in order; the answers of the steps that have one.
  #
  #   {:join, key}   `Group.join/3`'s request to shard 0 of this node
  #   {:ask, what}   asks shard 0 of this node: {:clock, ms}
  #                  (Fix.GroupProcShard), :note and {:busy, n}
  #                  (Fix.GroupLostHelloShard)
  #   {:answer, what}   the same with the answer kept: :has, :notes
  #   {:hold_b, ms}  shard 1 of this node takes no message for `ms`
  #   {:sleep, ms}
  def client(steps), do: Enum.flat_map(steps, &step/1)

  defp step({:join, key}),
    do: [
      Replica.local_request(
        @shard,
        {:join, nil, Data.generation(:g), key, self(), %{}},
        :infinity
      )
    ]

  defp step({:ask, what}) do
    _answer = ask(@shard, what)
    []
  end

  defp step({:answer, what}), do: [ask(@shard, what)]

  defp step({:hold_b, ms}) do
    :ok = ask(:g_replica_1, {:hold, ms})
    []
  end

  defp step({:sleep, ms}) do
    Process.sleep(ms)
    []
  end

  defp ask(shard, what) do
    send(shard, {:fix_ask, self(), what})
    receive do: ({:fix_answer, ^what, answer} -> answer)
  end
end

# A Fix.GroupProcShard with a number of turns of its anti-entropy timer,
# whose link can be busy and which notes what it sends.
defmodule Fix.GroupLostHelloShard do
  alias Group.Replica.Data
  @compile {:no_warn_undefined, [Data, Fix.GroupProcShard]}

  def init({turns, args}) do
    Process.put(:fix_turns, turns)
    Fix.GroupProcShard.init(args)
  end

  # from now on what is sent is noted
  def handle_info({:fix_ask, from, :note = what}, state) do
    Process.put(:fix_notes, [])
    answer(from, what, :ok, state)
  end

  def handle_info({:fix_ask, from, {:busy, n} = what}, state) do
    Process.put(:fix_busy, n)
    answer(from, what, :ok, state)
  end

  def handle_info({:fix_ask, from, :notes = what}, state),
    do: answer(from, what, Process.get(:fix_notes), state)

  # the members of "room" on this node, and whether this shard has a peer
  def handle_info({:fix_ask, from, :has = what}, state) do
    members = Data.pg_members(:g, 0, nil, "room") |> Enum.map(&elem(&1, 0))
    answer(from, what, {members, map_size(state.remote_shards)}, state)
  end

  def handle_info(message, state), do: Fix.GroupProcShard.handle_info(message, state)
  def handle_call(_request, _from, state), do: {:reply, :unknown, state}
  def handle_cast(_request, state), do: {:noreply, state}

  defp answer(from, what, answer, state) do
    send(from, {:fix_answer, what, answer})
    {:noreply, state}
  end
end

defmodule Fix.GroupLostHelloProps do
  # {left client's answers, right client's answers}; the right client's
  # pid is :r
  def answers(view) do
    {named(view, Map.get(view.result, :lcl)), named(view, Map.get(view.result, :rcl))}
  end

  defp named(view, {:ok, answers}) do
    r = Map.get(view.pids, :rcl)

    {:ok,
     Enum.map(answers, fn
       {pids, peers} when is_list(pids) -> {Enum.map(pids, &if(&1 == r, do: :r, else: &1)), peers}
       other -> other
     end)}
  end

  defp named(_view, other), do: other

  # The law: the right client joined "room", lives, and is in it on both
  # nodes at the end.
  def member_on_both(view) do
    case answers(view) do
      {{:ok, [{left, _} | _]}, {:ok, [:ok, {right, _} | _]}} -> left == [:r] and right == [:r]
      _ -> false
    end
  end

  # What the code ends with: what each shard sent since 500 (the left)
  # and 600 (the right), in order. The left shard's lease ends and it
  # probes (epoch 1); hello, heads and "ready" of the right one are
  # refused. At its next turn it probes again, is answered "ready", and
  # sends its hello (the first answer it has seen) and, as it has no
  # route, asks for the right one's. The probe of the third turn is the
  # one whose "ready" ends the discovery.
  def expected do
    {{:ok,
      [
        {[:r], 1},
        [{:probe, 1}, {:probe, 1}, :hello, :hello_request, :heads, :heads, :needs, :applied] ++
          [{:probe, 1}, :heartbeat]
      ]},
     {:ok,
      [
        :ok,
        {[:r], 1},
        [{:refused, :hello}, {:refused, :heads}, {:refused, {:ack, 1, true}}, :heartbeat] ++
          [:heads, {:ack, 1, true}, :hello, :heartbeat, :heads, :delta_batch, {:ack, 1, true}]
      ]}}
  end

  ## For `cover_finally:`

  # the right shard's hello and its "ready" were refused
  def lost(view) do
    sent = notes(view, :rcl)
    {:refused, :hello} in sent and {:refused, {:ack, 1, true}} in sent
  end

  # ... and then "ready" was sent again, the left shard asked for the
  # hello, and the right one sent it
  def made_again(view) do
    sent = notes(view, :rcl)
    {:ack, 1, true} in sent and :hello_request in notes(view, :lcl) and :hello in sent
  end

  defp notes(view, client) do
    case Map.get(view.result, client) do
      {:ok, answers} -> List.last(answers)
      _ -> []
    end
  end
end
