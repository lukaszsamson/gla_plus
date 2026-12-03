# Two shards of the UNMODIFIED Group.Replica (phoenixframework/group,
# 054b6cc), one on each node of a two-node scenario
# (test/step94_group_two_shards_test.exs). Each shard is a Fix.GroupShard
# (test/fixtures/group_run.ex): it owns the tables of its node.
defmodule Fix.GroupTwo do
  alias Group.Replica
  @compile {:no_warn_undefined, [Replica, Fix.GroupRun, Fix.GroupStub, Fix.GroupPrune]}

  # `:erlang.send_nosuspend(dest, msg, [:noconnect])`: sent when the
  # node is connected, `false` and nothing sent when it is not (the
  # model's send would begin a connection). The distribution buffer is
  # never busy.
  def send_nosuspend({_name, node} = dest, msg, _opts) do
    if :lists.member(node, Node.list()) do
      send(dest, msg)
      true
    else
      false
    end
  end

  def external_size(_term), do: 64
  def ok4(_a, _b, _c, _d), do: :ok

  # What is replaced on two nodes, beside Fix.GroupPrune.stubs/0. Against
  # the one-shard scenario of step 90: `:net_kernel.monitor_nodes/1` is
  # the model's own, and a send to the other node is one when the nodes
  # are connected. What each of Fix.GroupStub's leaves out is in the
  # test's @moduledoc.
  def stubs do
    Fix.GroupStub.stubs()
    |> Map.delete({:net_kernel, :monitor_nodes, 1})
    |> Map.put({:erlang, :send_nosuspend, 3}, {__MODULE__, :send_nosuspend})
    # replica.ex:2619, `Process.info(self(), :message_queue_len)`: 0. The
    # shard defers incoming frames when more than 64 messages wait; a
    # mailbox of the scenario holds 8 at most.
    |> Map.put({Process, :info, 2}, {Fix.GroupStub, :queue_len})
    # replica.ex:3868, `:erlang.external_size/1` of one stream's head: a
    # constant. A batch of heads is cut at 64_000 bytes; a scenario has
    # two streams.
    |> Map.put({:erlang, :external_size, 1}, {__MODULE__, :external_size})
    # replica.ex:6482: a Logger.error about the conflict
    |> Map.put({Replica, :log_default_registry_conflict, 4}, {__MODULE__, :ok4})
  end

  ## clients

  # after this nothing is on its way (`clock: :quiet`: time passes only
  # when no process can take a step)
  def quiet, do: Process.sleep(1_000)

  def reads(left, right), do: {Fix.GroupRun.read(left), Fix.GroupRun.read(right)}

  # nothing is asked for: what the shards do by themselves
  def watch(left, right) do
    quiet()
    reads(left, right)
  end

  # A client: `steps` in order, against the shard of its own node
  # (`mine`); the answers of the steps that have one, in order.
  #
  #   {:join, key}, {:leave, key}, {:register, key}, {:unregister, key}
  #       the request Group.join/3 (...) sends its shard, for this process
  #   :read     what both shards have: {left, right}, each
  #             {members of "room", owner of "k"}
  #   :mine     what the shard of this node has
  #   {:sleep, ms}
  #   {:member, key}, :kill   a process of its own that joins, and its end
  #   :quiet    until nothing is on its way
  #   :part, :heal   Node.disconnect/1 and Node.connect/1 of the other node
  #   {:tell, m}, {:wait, m}   to and from the other client
  #   :trap     trap exits; :signal  the exit signal that has arrived, if any
  def client(mine, left, right, other, steps) do
    Enum.flat_map(steps, &step(&1, mine, left, right, other))
  end

  defp step({:join, key}, mine, _left, _right, _other),
    do: [request(mine, {:join, nil, Fix.GroupRun.generation(mine), key, self(), %{}})]

  defp step({:leave, key}, mine, _left, _right, _other),
    do: [request(mine, {:leave, nil, Fix.GroupRun.generation(mine), key, self()})]

  defp step({:register, key}, mine, _left, _right, _other),
    do: [request(mine, {:register, nil, Fix.GroupRun.generation(mine), key, self(), %{}})]

  defp step({:unregister, key}, mine, _left, _right, _other),
    do: [request(mine, {:unregister, nil, Fix.GroupRun.generation(mine), key})]

  defp step(:read, _mine, left, right, _other), do: [reads(left, right)]

  # (while the nodes are parted: a message to the other shard would
  # connect them)
  defp step(:mine, mine, _left, _right, _other), do: [Fix.GroupRun.read(mine)]

  defp step(:quiet, _mine, _left, _right, _other) do
    quiet()
    []
  end

  defp step({:sleep, ms}, _mine, _left, _right, _other) do
    Process.sleep(ms)
    []
  end

  # a process of its own that joins `key` and waits; :kill ends it
  defp step({:member, key}, mine, _left, _right, _other) do
    client = self()

    pid =
      spawn(fn ->
        send(
          client,
          {:joined, request(mine, {:join, nil, Fix.GroupRun.generation(mine), key, self(), %{}})}
        )

        receive do: (:never -> :ok)
      end)

    Process.put(:member, pid)
    receive do: ({:joined, answer} -> [answer])
  end

  defp step(:kill, _mine, _left, _right, _other) do
    Process.exit(Process.get(:member), :kill)
    []
  end

  defp step(:part, mine, left, right, _other) do
    true = Node.disconnect(node(if mine == left, do: right, else: left))
    []
  end

  defp step(:heal, mine, left, right, _other) do
    true = Node.connect(node(if mine == left, do: right, else: left))
    []
  end

  # until this node has no other (the other side of a :part)
  defp step(:alone, _mine, _left, _right, _other) do
    alone()
    []
  end

  defp step({:tell, message}, _mine, _left, _right, other) do
    send(other, message)
    []
  end

  defp step({:wait, message}, _mine, _left, _right, _other) do
    receive do: (^message -> [])
  end

  defp step(:trap, _mine, _left, _right, _other) do
    Process.flag(:trap_exit, true)
    []
  end

  defp step(:signal, _mine, _left, _right, _other) do
    receive do
      {:EXIT, _from, reason} -> [{:signal, reason}]
    after
      0 -> [:no_signal]
    end
  end

  defp alone, do: if(Node.list() != [], do: alone())

  defp request(shard, request), do: Replica.local_request(shard, request, :infinity)

  # `take_priority_control_turn/2` (replica.ex:2687) in one clause. The
  # original has fifteen, one for each kind of message a shard takes
  # before the others in its mailbox, and each calls `handle_info/2`; the
  # generated module has the callback once for each (81 MB, which TLC
  # does not read). Here one clause takes the same fifteen kinds, the
  # first of them in the mailbox as there, and calls `handle_info/2`.
  def priority_turn(state, 0), do: state

  def priority_turn(state, remaining) do
    receive do
      msg
      when (elem(msg, 0) == :peer_connect and tuple_size(msg) == 7) or
             (elem(msg, 0) == :peer_connect_ack and tuple_size(msg) == 6) or
             (elem(msg, 0) == :replica_hello and tuple_size(msg) == 8) or
             (elem(msg, 0) == :replica_lane_hello and tuple_size(msg) == 7) or
             (elem(msg, 0) == :replica_authority_installed_local and tuple_size(msg) == 6) or
             (elem(msg, 0) == :replica_authority_dirty_local and tuple_size(msg) == 2) or
             (elem(msg, 0) == :replica_cluster_open_control_local and tuple_size(msg) == 7) or
             (elem(msg, 0) == :replica_cluster_close_control_local and tuple_size(msg) == 5) or
             (elem(msg, 0) == :replica_heartbeat and tuple_size(msg) == 7) or
             (elem(msg, 0) == :replica_hello_request and tuple_size(msg) == 3) or
             (elem(msg, 0) == :replica_cluster_open and tuple_size(msg) == 5) or
             (elem(msg, 0) == :replica_cluster_close and tuple_size(msg) == 5) or
             (elem(msg, 0) == :DOWN and tuple_size(msg) == 5 and elem(msg, 2) == :process) or
             (elem(msg, 0) == :nodeup and tuple_size(msg) == 2) or
             (elem(msg, 0) == :nodedown and tuple_size(msg) == 2) ->
        {:noreply, next} = Replica.handle_info(msg, state)
        priority_turn(next, remaining - 1)
    after
      0 -> state
    end
  end

  # The shard's own turns (no Fix.GroupPrune.in_order/0), with the
  # priority turn written in one clause.
  def turns, do: %{{Replica, :take_priority_control_turn, 2} => {__MODULE__, :priority_turn}}
end

defmodule Fix.GroupTwoProps do
  # the nodes a shard has a peer shard on
  def peers(view, name) do
    case Map.get(view.state, name) do
      %{remote_shards: shards} -> Map.keys(shards)
      _ -> nil
    end
  end

  def each_knows_the_other(view),
    do: length(peers(view, :lshard) || []) == 1 and length(peers(view, :rshard) || []) == 1

  def outcome(view), do: {view.result, peers(view, :lshard), peers(view, :rshard)}

  ## clients :lcl and :rcl of Fix.GroupTwo.client/5

  def answers(view), do: {Map.get(view.result, :lcl), Map.get(view.result, :rcl)}

  # The last answer of a client that came to its end is a read, and in
  # it the two shards have the same.
  defp same_at_the_end({:ok, answers}) do
    case List.last(answers) do
      {same, same} -> true
      _ -> false
    end
  end

  defp same_at_the_end(nil), do: true
  defp same_at_the_end({:exit, _}), do: true
  defp same_at_the_end(_), do: false

  # the read a client ended with: {left, right}, each {members, owner}
  defp last_read(view, name) do
    case Map.get(view.result, name) do
      {:ok, answers} -> List.last(answers)
      _ -> nil
    end
  end

  # At the end "k" has one owner, the same on both shards, as each
  # client that came to its end read it.
  def one_owner(view) do
    Enum.all?([:lcl, :rcl], fn name ->
      case last_read(view, name) do
        {{_, owner}, {_, owner}} -> owner != nil
        nil -> true
        _ -> false
      end
    end)
  end

  def both_read_the_same(view),
    do:
      same_at_the_end(Map.get(view.result, :lcl)) and same_at_the_end(Map.get(view.result, :rcl))
end
