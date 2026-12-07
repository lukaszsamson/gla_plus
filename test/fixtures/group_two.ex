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
  #   :claims   whose claims of "k" both shards have: {left, right}
  #
  # In what is read a process has a name, so that a property can say who
  # is expected: :l the client of the left node, :r the one of the right
  # node, :m the process of a {:member, key} step (a client names its
  # own).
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

  defp step(:read, mine, left, right, other) do
    {l, r} = reads(left, right)
    who = who(mine, left, other)
    [{named(l, who), named(r, who)}]
  end

  # (while the nodes are parted: a message to the other shard would
  # connect them)
  defp step(:mine, mine, left, _right, other),
    do: [named(Fix.GroupRun.read(mine), who(mine, left, other))]

  defp step(:claims, mine, left, right, other) do
    who = who(mine, left, other)
    [{names(claims(left), who), names(claims(right), who)}]
  end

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

  defp claims(shard) do
    send(shard, {:fix_claims, self()})
    receive do: ({:fix_claims, ^shard, pids} -> pids)
  end

  # {this client's name, the other client's name, the other client}
  defp who(mine, left, other), do: if(mine == left, do: {:l, :r, other}, else: {:r, :l, other})

  defp named({members, owner}, who), do: {names(members, who), name(owner, who)}

  # (at most two; in the order of the names, whatever the order of the pids)
  defp names(pids, who) do
    case Enum.map(pids, &name(&1, who)) do
      [a, b] when a > b -> [b, a]
      names -> names
    end
  end

  defp name(nil, _who), do: nil

  defp name(pid, {me, other_name, other}) do
    cond do
      pid == self() -> me
      pid == other -> other_name
      pid == Process.get(:member) -> :m
      true -> pid
    end
  end

  defp request(shard, request), do: Replica.local_request(shard, request, :infinity)

  # `take_priority_control_turn/2` (replica.ex:2687) in one clause. The
  # original has fifteen, one for each kind of message a shard takes
  # before the others in its mailbox, and each calls `handle_info/2`; the
  # generated module had the callback once for each (81 MB, which TLC
  # did not read). Here one clause takes the same fifteen kinds, the
  # first of them in the mailbox as there, and calls `handle_info/2`.
  # (Since step 95 the original is translated as it is, and gives the
  # same states: test/step94_group_two_shards_test.exs.)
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

# A Fix.GroupShard that can also be asked whose claims of "k" it has
# (`Group.Replica.Data.registry_claims/4`: the registrations of every
# origin, of which `reconcile_registry_projection/5` selects the owner).
defmodule Fix.GroupTwoShard do
  @compile {:no_warn_undefined, [Group.Replica.Data, Fix.GroupShard]}

  def init(time), do: Fix.GroupShard.init(time)

  def handle_info({:fix_claims, from}, state) do
    pids =
      Group.Replica.Data.registry_claims(:g, 0, nil, "k") |> Enum.map(&elem(&1, 0)) |> Enum.sort()

    send(from, {:fix_claims, self(), pids})
    {:noreply, state}
  end

  def handle_info(message, state), do: Fix.GroupShard.handle_info(message, state)
  def handle_call(_request, _from, state), do: {:reply, :unknown, state}
  def handle_cast(_request, state), do: {:noreply, state}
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

  # The same law as an observation for `GlaPlus.Laws.converges/3`: what a
  # client read last of the shard on one side. A client that is not
  # there, or that ended with an exit, read nothing, the same nothing of
  # both sides; one that did not come to its end, or whose last answer
  # is no read, has another nothing for each side (and so fails the law,
  # as it fails `both_read_the_same/1`).
  def last_read_of(view, {client, side}) do
    case Map.get(view.result, client) do
      {:ok, answers} ->
        case List.last(answers) do
          {left, right} -> if side == :left, do: left, else: right
          _ -> {:no_read, side}
        end

      nil ->
        nil

      {:exit, _} ->
        nil

      _ ->
        {:no_read, side}
    end
  end

  ## What is read, scenario by scenario: every answer of every client.
  ## (`both_read_the_same/1` says that the two shards agree at the end,
  ## which two shards that both lost a member do.)

  # both shards have these members of "room" and nobody is registered
  defp room(members), do: {{members, nil}, {members, nil}}

  def nothing(view), do: Map.get(view.result, :obs) == {:ok, room([])}

  def join(view), do: answers(view) == {{:ok, [:ok, room([:l])]}, nil}

  def join_and_leave(view),
    do: answers(view) == {{:ok, [:ok, room([:l]), :ok, room([])]}, nil}

  def join_on_each_side(view) do
    all = {:ok, [:ok, room([:l, :r])]}
    answers(view) == {all, all}
  end

  def member_killed(view),
    do: answers(view) == {{:ok, [:ok, room([:m]), room([])]}, nil}

  # each side has its own member while parted, both have both after
  def joins_while_parted(view) do
    answers(view) ==
      {{:ok, [:ok, {[:l], nil}, room([:l, :r])]}, {:ok, [:ok, {[:r], nil}, room([:l, :r])]}}
  end

  # the left member: there on both sides, not on the right while parted,
  # on both again
  def gone_while_parted(view) do
    answers(view) ==
      {{:ok, [:ok, room([:l]), {[:l], nil}, room([:l])]}, {:ok, [{[], nil}, room([:l])]}}
  end

  def dies_while_parted(view),
    do: answers(view) == {{:ok, [:ok, room([:m]), {[], nil}, room([])]}, nil}

  ## "k" registered on both sides. A client answers
  ## [register, signal, claims, read].

  # what a client has at the end when `owner` has the key: its claim is
  # the only one on both shards, and both name it
  defp registered(register, signal, owner),
    do: {:ok, [register, signal, {[owner], [owner]}, {{[], owner}, {[], owner}}]}

  defp conflict_signal, do: {:signal, {:group_registry_conflict, "k", %{}}}

  # the second to arrive at a shard that had the first was refused
  defp first_kept(view, :l),
    do:
      answers(view) ==
        {registered(:ok, :no_signal, :l), registered({:error, :taken}, :no_signal, :l)}

  defp first_kept(view, :r),
    do:
      answers(view) ==
        {registered({:error, :taken}, :no_signal, :r), registered(:ok, :no_signal, :r)}

  # both were registered: `winner` keeps the key, the other was sent the
  # signal and has no claim
  defp decided(view, :l),
    do: answers(view) == {registered(:ok, :no_signal, :l), registered(:ok, conflict_signal(), :l)}

  defp decided(view, :r),
    do: answers(view) == {registered(:ok, conflict_signal(), :r), registered(:ok, :no_signal, :r)}

  # Registered on both sides of a partition: both were answered :ok, and
  # after the heal the rule decides (the later time; of equal times the
  # greater pid).
  def parted_right_wins(view), do: decided(view, :r)
  def parted_left_wins(view), do: decided(view, :l)

  # Registered at once, connected: the first to arrive at both shards
  # keeps the key and the other is refused; or each shard had its own
  # client's first, and the rule decides.
  def connected_right_wins(view),
    do: first_kept(view, :l) or first_kept(view, :r) or decided(view, :r)

  def connected_left_wins(view),
    do: first_kept(view, :l) or first_kept(view, :r) or decided(view, :l)
end
