# For a real node only (never part of a model): the steps of a scenario
# of Fix.GroupNodeRestartSteps done by a process of a `:peer` node with
# the whole of Group, unmodified, through Group's public functions
# (test/step101_group_node_restart_test.exs, with GlaPlus.TwoNodes and
# GlaPlus.ThreeNodes, which stop a node and start it again when a
# client asks for it with GlaPlus.Node).
#
# Against the model's client (Fix.GroupNodeRestart.client/3):
#
#   * `{:start, _, _}` starts Group (its supervision tree, one shard)
#     with an anti-entropy interval of five minutes and a lease of ten:
#     no turn of anti-entropy and no end of a lease in a run, as in the
#     model. The time of a registration is the node's clock and the
#     generation is the code's own.
#   * a sleep ends at its moment on a clock that starts when the client
#     does. Stopping a node and starting it takes real time (a second or
#     two), and nothing in the model: the client that asks writes how
#     long it took to a file beside the modules, and the clocks of all
#     clients that ran by then stand still for that long. The client of
#     the node that started again starts its clock when it starts.
#   * what is read is `Group.members/2`, `Group.member_count/2`,
#     `Group.lookup/2` and `Group.Replica.Data.registry_claims/4`.
defmodule Fix.GroupNodeRestartPeer do
  @compile {:no_warn_undefined,
            [Group, Group.Replica, Group.Replica.Data, Fix.GroupPeerRun, GlaPlus.Node]}
  @name :g

  for name <- Fix.GroupNodeRestartSteps.names() ++ Fix.GroupNodeRestartSteps.shard_names(),
      {side, index} <- [a: 0, b: 1, b2: 2] do
    def unquote(:"#{name}_#{side}")(other) do
      {_links, _auto, steps} = Fix.GroupNodeRestartSteps.steps(unquote(name))
      clients = if unquote(side) == :a, do: {self(), other}, else: {other, self()}
      run(Enum.at(steps, unquote(index)), unquote(side), clients)
    end
  end

  for name <- Fix.GroupNodeRestartSteps.names3(), {side, index} <- [a: 0, b: 1, c: 2, b2: 3] do
    def unquote(:"#{name}_#{side}")(x, y) do
      {_links, _auto, steps} = Fix.GroupNodeRestartSteps.steps(unquote(name))

      clients =
        case unquote(side) do
          :a -> {self(), x, y}
          :c -> {x, y, self()}
          _b -> {x, self(), y}
        end

      run(Enum.at(steps, unquote(index)), unquote(side), clients)
    end
  end

  # What a process that monitors the group is sent when a node stops
  # (`Group.monitor/2`; real nodes only: the model's shards notify
  # nobody). a monitors every key; b joins "room" and registers "k";
  # a stops b. `:events`: the events that have arrived, each
  # `{type, key, whose, reason}`, sorted.
  def events_a(b) do
    alias Fix.GroupNodeRestartSteps, as: Steps

    [
      {0, {:start, 1, 1}},
      {0, :watch},
      {1500, :events},
      {2000, {:stop, :b}},
      {2500, :events},
      {2500, :read}
    ]
    |> Steps.timeline()
    |> run(:a, {self(), b})
  end

  # The integer of the generation Group makes on a node, before the
  # node stops and when it has started again (real nodes only: in the
  # model the scenario says what it is).
  def generation_a(b) do
    alias Fix.GroupNodeRestartSteps, as: Steps

    [{0, {:start, 1, 1}}, {1000, {:stop, :b}}, {1100, {:start_node, :b}}]
    |> Steps.timeline()
    |> run(:a, {self(), b})
  end

  def generation_b(a), do: run([{:start, 2, 1}, :counter], :b, {a, self()})
  def generation_b2(a), do: run([{:start, 3, 1}, :counter], :b2, {a, self()})

  def events_b(a) do
    alias Fix.GroupNodeRestartSteps, as: Steps

    [{100, {:start, 2, 1}}, {1100, {:join, "room"}}, {1200, {:register, "k"}}]
    |> Steps.timeline()
    |> run(:b, {a, self()})
  end

  defp run(steps, me, clients) do
    started = now()
    timeline_note("start #{me} #{started}")

    {answers, _at} =
      Enum.reduce(steps, {[], 0}, fn step, {answers, at} ->
        case step do
          {:sleep, ms} ->
            {answers, wait(started, at + ms)}

          _ ->
            Process.put(:clock, {started, at})
            {answers ++ step(step, me, clients), at}
        end
      end)

    answers
  end

  defp now, do: System.os_time(:millisecond)

  # (a moment more than this late is written down, see wait/2)
  @late_ms 150

  # until the moment `at` of this client's clock, which stands still
  # while a node is stopped or started
  defp wait(started, at) do
    left = started + at + stood_still(started) - now()

    if left > 0 do
      Process.sleep(min(left, 20))
      wait(started, at)
    else
      # (a moment that came much later than it was due: a step before it
      # took longer than the time to it, and the run is not the model's
      # timeline; test/step101 says so when the outcome differs)
      if -left > @late_ms, do: timeline_note("late #{node()} #{at} #{-left}")
      at
    end
  end

  defp timeline_note(line),
    do: File.write(Path.join(Path.dirname(pauses_file()), "timeline"), line <> "\n", [:append])

  defp pauses_file, do: Path.join(Path.dirname(:code.which(__MODULE__)), "pauses")

  defp pauses do
    case File.read(pauses_file()) do
      {:ok, binary} when binary != "" -> :erlang.binary_to_term(binary)
      _ -> []
    end
  end

  # the pauses that began after this client had started; one that has
  # not ended yet (`:open`) has lasted until now
  defp stood_still(started) do
    Enum.sum(
      for {began, ms} <- pauses(),
          began >= started,
          do: if(ms == :open, do: max(now() - began, 0), else: ms)
    )
  end

  # A stop or a start of a node takes real time and none in the model:
  # the clocks of the clients stand still for it. The pause is written
  # when it begins (open) and again when it ends. (Written only at the
  # end, a client of another node whose moment came while the node was
  # being stopped went on at that moment: before the stop, on the model's
  # timeline after it.)
  defp pause(fun) do
    began = now()
    write_pauses([{began, :open} | pauses()])
    result = fun.()
    write_pauses(List.keyreplace(pauses(), began, 0, {began, now() - began}))
    result
  end

  # (one client pauses at a time: the one that stops and starts nodes)
  defp write_pauses(pauses) do
    path = pauses_file()
    File.write!(path <> ".new", :erlang.term_to_binary(pauses))
    File.rename!(path <> ".new", path)
  end

  defp step({:start, _time, _counter}, _me, _clients) do
    :ok =
      Fix.GroupPeerRun.start(
        replicated_anti_entropy_interval: 300_000,
        replicated_peer_lease_timeout: 600_000
      )

    []
  end

  defp step({:join, key}, _me, _clients), do: [Group.join(@name, key, %{})]
  defp step({:leave, key}, _me, _clients), do: [Group.leave(@name, key)]
  defp step({:register, key}, _me, _clients), do: [Group.register(@name, key, %{})]
  defp step({:unregister, key}, _me, _clients), do: [Group.unregister(@name, key)]

  defp step(:read, me, clients) do
    members = Group.members(@name, "room") |> Enum.map(&elem(&1, 0))

    owner =
      case Group.lookup(@name, "k") do
        nil -> nil
        {pid, _meta} -> pid
      end

    claims = Group.Replica.Data.registry_claims(@name, 0, nil, "k") |> Enum.map(&elem(&1, 0))

    [
      {names(members, me, clients), Group.member_count(@name, "room"), name(owner, me, clients),
       names(claims, me, clients)}
    ]
  end

  defp step(:peers, _me, clients) do
    shard = Process.whereis(Group.Replica.shard_name(@name, 0))
    nodes = Map.keys(:sys.get_state(shard).remote_shards)
    all = if tuple_size(clients) == 3, do: [:a, :b, :c], else: [:a, :b]
    [for(n <- all, node_of(n, clients) in nodes, do: n)]
  end

  defp step({:authority, of}, _me, clients),
    do: [Group.Replica.Data.remote_generation(@name, node_of(of, clients)) != nil]

  defp step({:part, other}, _me, clients) do
    true = Node.disconnect(node_of(other, clients))
    []
  end

  defp step({:heal, other}, _me, clients) do
    true = Node.connect(node_of(other, clients))
    []
  end

  defp step({:stop, other}, _me, clients) do
    :ok = pause(fn -> GlaPlus.Node.stop(node_of(other, clients)) end)
    []
  end

  defp step({:start_node, other}, _me, clients) do
    :ok = pause(fn -> GlaPlus.Node.start(node_of(other, clients)) end)
    []
  end

  defp step(:trap, _me, _clients) do
    Process.flag(:trap_exit, true)
    []
  end

  defp step(:signal, _me, _clients) do
    receive do
      {:EXIT, _from, reason} -> [{:signal, reason}]
    after
      0 -> [:no_signal]
    end
  end

  # the shard of this node is suspended for that long on this client's
  # clock (a process of its own holds the suspension)
  defp step({:hold, ms}, _me, _clients) do
    shard = Process.whereis(Group.Replica.shard_name(@name, 0))
    {started, at} = Process.get(:clock)
    client = self()

    spawn(fn ->
      true = :erlang.suspend_process(shard)
      send(client, :held)
      wait(started, at + ms)
      :erlang.resume_process(shard)
    end)

    receive do: (:held -> [])
  end

  # Step 102. The shard of this node is lost: it is suspended
  # (`:sys.suspend/1`), so that it takes nothing more of what it is
  # sent ...
  defp step(:lose_shard, _me, _clients) do
    :ok = :sys.suspend(Process.whereis(Group.Replica.shard_name(@name, 0)))
    []
  end

  # ... and is killed, with what it was sent. Its supervisor starts
  # another, which has the tables (they are `Group.Replica.Data`'s).
  # Back when that one answers.
  defp step(:shard_again, _me, _clients) do
    old = Process.whereis(Group.Replica.shard_name(@name, 0))
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    receive do: ({:DOWN, ^ref, :process, ^old, _reason} -> :ok)
    new_shard(old)
    []
  end

  defp step({:helper, {:register, key}}, _me, _clients) do
    client = self()

    spawn(fn ->
      Process.flag(:trap_exit, true)
      send(client, {:helper_answer, Group.register(@name, key, %{})})
      receive do: ({:EXIT, _from, reason} -> send(client, {:helper_signal, reason}))
      receive do: (:never -> :ok)
    end)

    []
  end

  defp step(:helper_answer, _me, _clients) do
    receive do: ({:helper_answer, answer} -> [answer])
  end

  defp step(:helper_signal, _me, _clients) do
    receive do
      {:helper_signal, reason} -> [{:signal, reason}]
    after
      0 -> [:no_signal]
    end
  end

  defp step(:watch, _me, _clients) do
    :ok = Group.monitor(@name, :all)
    []
  end

  defp step(:events, me, clients), do: [Enum.sort(events(me, clients))]
  defp step(:counter, _me, _clients), do: [elem(Group.Replica.Data.generation(@name), 0)]

  defp new_shard(old) do
    case Process.whereis(Group.Replica.shard_name(@name, 0)) do
      pid when is_pid(pid) and pid != old ->
        _ = :sys.get_status(pid)
        :ok

      _ ->
        Process.sleep(5)
        new_shard(old)
    end
  end

  defp events(me, clients) do
    receive do
      {:group, events, _info} ->
        for(e <- events, do: {e.type, e.key, name(e.pid, me, clients), e.reason}) ++
          events(me, clients)
    after
      0 -> []
    end
  end

  defp node_of(:a, clients), do: node(elem(clients, 0))
  defp node_of(:b, clients), do: node(elem(clients, 1))
  defp node_of(:c, clients), do: node(elem(clients, 2))

  defp names(pids, me, clients), do: pids |> Enum.map(&name(&1, me, clients)) |> Enum.sort()

  defp name(nil, _me, _clients), do: nil

  # (the client of the node that started again is not given the pid of
  # the first client of b: for it, and for it only, :b is a process of
  # its own node that it is not)
  defp name(pid, me, clients) do
    cond do
      pid == elem(clients, 0) -> :a
      tuple_size(clients) == 3 and pid == elem(clients, 2) -> :c
      me == :b2 and pid == self() -> :b2
      me == :b2 and node(pid) == node() -> :b
      pid == elem(clients, 1) -> :b
      node(pid) == node(elem(clients, 1)) -> :b2
      node(pid) == node(elem(clients, 0)) -> :a2
      true -> pid
    end
  end
end
