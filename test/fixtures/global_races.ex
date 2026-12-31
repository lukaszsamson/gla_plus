defmodule Fix.GlobalRaces do
  # Programs for test/step155_global_races_test.exs: what :global does
  # between the end of a connection, the nodedown its name server handles,
  # the nodeup of the next connection and the exchange of names. They run
  # in the model and on real nodes (GlaPlus.TwoNodes, GlaPlus.ThreeNodes
  # with connect_all: true).

  def idle(_, _), do: :ok

  defp holder, do: spawn(fn -> receive do: (:never -> :ok) end)

  # ---- a name on each side of a cut, the second registered when the
  # link is there again (the message makes it). The second node registers
  # another process, so that the resolver's kill does not end the one
  # whose result is read.
  def first(b, _c), do: first2(b)
  def second(a, _c), do: second2(a)

  # (a property that the run with both names breaks)
  def not_both(view) do
    view.result.alice != {:ok, :yes} or view.result.bob != {:ok, :yes}
  end

  # (a property that a run with these three results breaks: a search that
  # finds it shows that the model has the run)
  def not_end(view, alice, bob, carol) do
    view.result != %{alice: {:ok, alice}, bob: {:ok, bob}, carol: {:ok, carol}}
  end

  def first2(b) do
    true = Node.disconnect(node(b))
    r = :global.register_name(:n, self())
    send(b, :go)
    r
  end

  def second2(_a) do
    receive do: (:go -> :ok)
    :global.register_name(:n, holder())
  end

  # ---- the same with the second node's own process under the name, a
  # sync and a message back: the first waits for it, or for the news that
  # the second process is dead (a process of the second node watches it).
  def waits(b, _c), do: waits2(b)
  def answers(a, _c), do: answers2(a)

  def waits2(b) do
    true = Node.disconnect(node(b))
    r = :global.register_name(:n, self())
    send(b, :go)

    receive do
      :done -> {r, :done}
      {:down, reason} -> {r, reason}
    end
  end

  def answers2(a) do
    receive do: (:go -> :ok)
    me = self()

    spawn(fn ->
      ref = Process.monitor(me)
      receive do: ({:DOWN, ^ref, _, _, reason} -> send(a, {:down, reason}))
    end)

    r = :global.register_name(:n, self())
    :ok = :global.sync()
    send(a, :done)
    r
  end

  # ---- a message to the node that will ask for the disconnect, sent
  # before the name server of the sender's node can have reported the
  # lost connection: it is in the connection before the report.
  def tells_third(b, c) do
    true = Node.disconnect(node(b))
    send(c, :go)
    :sent
  end

  def told(_a, _b) do
    receive do: (:go -> :got)
  end

  # ---- the same with other signals than a message (the third process is
  # ready before: it traps exits)
  def exits_third(b, c) do
    receive do: (:ready -> :ok)
    true = Node.disconnect(node(b))
    Process.exit(c, :bye)
    :sent
  end

  def links_third(b, c) do
    receive do: (:ready -> :ok)
    true = Node.disconnect(node(b))

    spawn(fn ->
      Process.link(c)
      exit(:bye)
    end)

    :sent
  end

  def traps(a, _b) do
    Process.flag(:trap_exit, true)
    send(a, :ready)
    receive do: ({:EXIT, _, why} -> why)
  end

  # a monitor of the third process, whose end is on its way back or is
  # overtaken by the end of the connection. The request to end is not
  # lost.
  def watches_third(b, c) do
    receive do: (:ready -> :ok)
    true = Node.disconnect(node(b))
    ref = Process.monitor(c)
    send(c, :stop)
    receive do: ({:DOWN, ^ref, _, _, why} -> why)
  end

  def watched(a, _b) do
    send(a, :ready)
    receive do: (:stop -> exit(:bye))
  end

  # the third process watches one of the first node, which ends: the DOWN
  # is ahead of the report
  def ends_watched(b, c) do
    pid = spawn(fn -> receive do: (:stop -> exit(:bye)) end)
    send(c, {:watch, pid})
    receive do: (:watching -> :ok)
    true = Node.disconnect(node(b))
    send(pid, :stop)
    :sent
  end

  def hears_end(a, _b) do
    receive do: ({:watch, pid} -> Process.monitor(pid))
    send(a, :watching)
    receive do: ({:DOWN, _, _, _, why} -> why)
  end

  # ---- a server started under a global name. The second (larger) node
  # starts it (its own name server is asked for the lock first), waits
  # until its node has the name and asks the first node. The new process
  # registers itself on one node after the other, as register_name/2.
  def starts(a, how) do
    spawn(fn -> how.() end)
    name_there()
    send(a, :go)
    :ok
  end

  def starts_server(a),
    do: starts(a, fn -> GenServer.start(Fix.GlobalRaces.Srv, :ok, name: {:global, :n}) end)

  def starts_statem(a),
    do: starts(a, fn -> :gen_statem.start({:global, :n}, Fix.GlobalRaces.Sm, :ok, []) end)

  def starts_supervisor(a) do
    starts(a, fn ->
      {:ok, _} = Supervisor.start_link([], strategy: :one_for_one, name: {:global, :n})
      receive do: (:never -> :ok)
    end)
  end

  def asked(_a) do
    receive do: (:go -> :ok)
    :global.whereis_name(:n) != :undefined
  end

  defp name_there do
    if :global.whereis_name(:n) == :undefined, do: name_there(), else: :ok
  end

  # for real nodes: the first node's name server is stopped the moment it
  # has given the lock, what the registrar writes waits in its mailbox.
  # The lock can come and go unseen: the second node then has the name and
  # says so, and the run is {:missed, _} (GlaPlus.RealRuns.counted/3).
  def asked_held(b) do
    me = self()
    server = Process.whereis(:global_name_server)
    holder = spawn(fn -> hold_when_locked(server, me) end)
    send(b, :armed)

    receive do
      :held ->
        there = asked(b)
        send(holder, :release)
        there

      :go ->
        send(holder, :release)
        {:missed, :lock}
    end
  end

  # (`:release` before the lock was seen: it is not looked for any more)
  defp hold_when_locked(process, tell) do
    if :ets.member(:global_locks, :global) do
      true = :erlang.suspend_process(process)
      send(tell, :held)
      receive do: (:release -> :erlang.resume_process(process))
    else
      receive do
        :release -> :ok
      after
        0 -> hold_when_locked(process, tell)
      end
    end
  end

  # (for real nodes: until `fun` is true, for half a minute at most, which
  # is longer than the harness waits; then false)
  defp until(fun, tries \\ 3_000) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(10) && until(fun, tries - 1)
    end
  end

  def starts_server_held(a), do: when_armed(a, &starts_server/1)
  def starts_statem_held(a), do: when_armed(a, &starts_statem/1)
  def starts_supervisor_held(a), do: when_armed(a, &starts_supervisor/1)

  defp when_armed(a, f) do
    receive do: (:armed -> :ok)
    f.(a)
  end

  # ... a start on each node at once: one of them finds the name taken
  def races(_other) do
    case GenServer.start(Fix.GlobalRaces.Srv, :ok, name: {:global, :n}) do
      {:ok, pid} -> {:mine, node(pid) == node()}
      {:error, {:already_started, :undefined}} -> :nobody
      {:error, {:already_started, pid}} -> {:theirs, node(pid) != node()}
    end
  end

  # ... whose init/1 gives no server: the name is there while it runs and
  # removed before the starter is told
  def refuses(a) do
    r = GenServer.start(Fix.GlobalRaces.Srv, :stop, name: {:global, :n})
    after_it = :global.whereis_name(:n)
    send(a, :go)
    {r, after_it}
  end

  def looks(_b) do
    first = :global.whereis_name(:n) != :undefined
    receive do: (:go -> :ok)
    {first, :global.whereis_name(:n) != :undefined}
  end

  # ... with a name on each side of a cut
  def starts_apart(b) do
    true = Node.disconnect(node(b))
    {:ok, _} = GenServer.start(Fix.GlobalRaces.Srv, :ok, name: {:global, :n})
    send(b, :go)
    :ok
  end

  def starts_too(_a) do
    receive do: (:go -> :ok)

    case GenServer.start(Fix.GlobalRaces.Srv, :ok, name: {:global, :n}) do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :taken
      {:error, :killed} -> :killed
    end
  end

  # ---- a second cut that can come while the names are exchanged. The
  # lockers then delete their lock on each other's node, which connects
  # the nodes again.
  def cuts_twice(b) do
    true = Node.disconnect(node(b))
    true = Node.connect(node(b))
    Node.disconnect(node(b))
  end

  def nothing(_), do: :ok
  def links(view), do: view.links

  # for real nodes: the second cut comes when the second node has locked.
  # What the first is connected to when the link is there again (or when
  # it has not come for some seconds). The lock can come and go unseen:
  # the names are exchanged then, which the second node sees, and the run
  # is {:missed, _}.
  def cuts_when_locked(b) do
    receive do: (:armed -> :ok)
    true = Node.disconnect(node(b))
    Process.sleep(200)
    true = Node.connect(node(b))

    receive do
      :missed ->
        {:missed, :lock}

      :held ->
        :ok = :net_kernel.monitor_nodes(true)
        true = Node.disconnect(node(b))
        receive do: ({:nodedown, _} -> :ok)

        receive do
          {:nodeup, _} -> :ok
        after
          10_000 -> :ok
        end

        Node.list()
    end
  end

  def holds_lock(a) do
    me = self()
    server = Process.whereis(:global_name_server)
    :ok = :net_kernel.monitor_nodes(true)
    holder = spawn(fn -> hold_when_locked(server, me) end)
    send(a, :armed)
    receive do: ({:nodedown, _} -> :ok)
    receive do: ({:nodeup, _} -> :ok)
    # (a call to the server waits while it is held)
    spawn(fn ->
      synced = fn -> :gen_server.call(:global_name_server, :get_synced, :infinity) end
      if until(fn -> node(a) in synced.() end), do: send(me, :exchanged)
    end)

    receive do
      :held ->
        send(a, :held)
        Process.sleep(500)
        send(holder, :release)
        :ok

      :exchanged ->
        send(holder, :release)
        send(a, :missed)
        :ok
    end
  end

  # ---- a name of the second node is replaced by the first, and a cut
  # comes. The request can reach the second node over a new connection,
  # when the registrar's lock is gone there: the node drops the name,
  # its own process too.
  def replaces(b) do
    receive do: (:registered -> :ok)
    me = self()
    spawn(fn -> :global.re_register_name(:n, me) end)
    Node.disconnect(node(b))
  end

  def replaced(a) do
    :yes = :global.register_name(:n, self())
    send(a, :registered)
    owner = owner()
    {owner, Node.list()}
  end

  defp owner do
    case :global.whereis_name(:n) do
      :undefined -> :none
      pid -> node(pid)
    end
  end

  # for real nodes: the first node's registrar is stopped between the
  # lock and the request, until the second node has forgotten the lock
  # (which that node says of itself: a message to the first would connect
  # them)
  def replaces_held(b) do
    receive do: (:registered -> :ok)
    me = self()
    registrar = registrar()
    holder = spawn(fn -> hold_when_locked(registrar, me) end)
    spawn(fn -> :global.re_register_name(:n, me) end)
    receive do: (:held -> :ok)
    true = Node.disconnect(node(b))
    Process.sleep(500)
    send(holder, :release)
    :ok
  end

  # What the node has under the name when it is connected again, one owner
  # after the other, until it is the first node (the names are exchanged
  # some hundred milliseconds after the nodeup). {:missed, _}: the
  # request came before the cut, or the lock was still there when the
  # nodes were connected again. (After a request before the cut the name is
  # the first node's, or nobody's when the name server has handled the
  # nodedown: the trace says that there was one. A name that is gone after
  # the cut without a request is a result, `{:lost_at_the_cut, _}`.)
  def replaced_held(a) do
    :erlang.trace(Process.whereis(:global_name_server), true, [:receive])
    :ok = :net_kernel.monitor_nodes(true)
    :yes = :global.register_name(:n, self())
    send(a, :registered)
    receive do: ({:nodedown, _} -> :ok)
    before = owner()
    requested = before != node() and requested_by?(node(a))
    me = self()

    # (the lock is gone before the nodes are connected again: seen by a
    # process that looks until one of the two has happened)
    spawn(fn -> send(me, {:unlocked, unlocked_first?(node(a))}) end)
    receive do: ({:nodeup, _} -> :ok)
    owners = owners_until(node(a), [])
    unlocked = receive do: ({:unlocked, first} -> first)

    cond do
      requested -> {:missed, :registrar}
      before != node() -> {:lost_at_the_cut, {before, owners}}
      not unlocked -> {:missed, :lock}
      true -> owners -- [node()]
    end
  end

  # Has the name server got a request for the name from that node?
  defp requested_by?(other) do
    delivered = :erlang.trace_delivered(:all)
    receive do: ({:trace_delivered, :all, ^delivered} -> :ok)

    receive do
      {:trace, _, :receive, {:"$gen_call", _, {:register, :n, pid, _}}} when node(pid) == other ->
        true
    after
      0 -> false
    end
  end

  defp unlocked_first?(other) do
    cond do
      not :ets.member(:global_locks, :global) -> true
      other in Node.list() -> false
      true -> unlocked_first?(other)
    end
  end

  # (without a limit: the harness has one, and says where it waited)
  defp owners_until(last, seen) do
    case owner() do
      ^last ->
        Enum.reverse([last | seen])

      owner ->
        Process.sleep(1)
        owners_until(last, if(owner in Enum.take(seen, 1), do: seen, else: [owner | seen]))
    end
  end

  defp registrar do
    {:links, links} = Process.info(Process.whereis(:global_name_server), :links)

    Enum.find(links, fn p ->
      is_pid(p) and
        Process.info(p, :current_function) ==
          {:current_function, {:global, :loop_the_registrar, 0}}
    end)
  end

  # ---- for real nodes only: name servers that are slow at the wrong
  # moment (suspended here). The third node's handles the two reports of
  # the lost connection when the two nodes are connected again and each
  # lists the other as pending; the second node's handles what it got
  # after the first node has acted. Each of the two then removes the
  # other and ignores the other's request to disconnect: the connection
  # stays, no names are exchanged over it, and sync/0 does not return.
  # rejoins/2 is the program without the slow name servers, whose ends the
  # model has.
  def rejoins(b, _c) do
    true = Node.disconnect(node(b))
    true = Node.connect(node(b))
    synced = :global.sync()
    {synced, Enum.sort(Node.list())}
  end

  def held_rejoin(b, c) do
    receive do: (:held -> :ok)
    true = Node.disconnect(node(b))
    true = Node.connect(node(b))
    Process.sleep(300)
    send(b, :hold)
    receive do: (:held -> :ok)
    send(c, :release)
    Process.sleep(300)
    send(b, :release)
    Process.sleep(500)
    me = self()
    spawn(fn -> send(me, {:synced, :global.sync()}) end)

    synced_or_waits(b)
  end

  # (it waits if it has not returned for five seconds in which nothing
  # but the second node was connected; else it is waited for)
  defp synced_or_waits(b) do
    before = Node.list()

    receive do
      {:synced, r} -> {r, Enum.sort(Node.list())}
    after
      5_000 ->
        if before == [node(b)] and Node.list() == before,
          do: {:sync_waits, before},
          else: synced_or_waits(b)
    end
  end

  def holds_later(a, _c) do
    receive do: (:hold -> :ok)
    holds_reports(a, nil)
  end

  def holds_reports(a, _b) do
    :ok = :sys.suspend(:global_name_server)
    send(a, :held)

    # (the request can be lost with the connection)
    receive do
      :release -> :ok
    after
      3_000 -> :ok
    end

    :sys.resume(:global_name_server)
  end

  # ---- controls
  def stopper(b, _c), do: GlaPlus.Node.stop(node(b))
  def known(_b, _c), do: Node.list(:known)

  def reasons(_b, _c) do
    :net_kernel.monitor_nodes(true, nodedown_reason: true)
  end

  def hidden(_b, _c) do
    :net_kernel.monitor_nodes(true, node_type: :hidden)
  end

  def res(_name, p1, _p2), do: p1

  # a name on each side with a resolver of the program's, and a second
  # disconnect that can come while that resolver runs
  def left(b) do
    receive do: (:watching -> :ok)
    true = Node.disconnect(node(b))
    :yes = :global.register_name(:n, self(), &__MODULE__.res/3)
    receive do: (:registered -> :ok)
    Node.disconnect(node(b))
  end

  def right(a) do
    :ok = :net_kernel.monitor_nodes(true)
    send(a, :watching)
    receive do: ({:nodedown, _} -> :ok)
    r = :global.register_name(:n, holder(), &__MODULE__.res/3)
    send(a, :registered)
    r
  end

  # Hold the first invocation across a disconnect. The locker can
  # reconnect. The second invocation picks the local name immediately.
  def hold(_name, other, own) do
    if :persistent_term.get(:resolved, false) do
      own
    else
      :persistent_term.put(:resolved, true)
      send(own, {:resolver, self()})
      receive do: (:go -> other)
    end
  end

  def cut_resolver(b) do
    true = Node.disconnect(node(b))
    :yes = :global.register_name(:n, self(), &__MODULE__.hold/3)
    send(b, :go)

    receive do
      {:resolver, worker} ->
        ref = Process.monitor(worker)
        true = Node.disconnect(node(b))
        receive do: ({:DOWN, ^ref, _, _, r} -> r)

      :taken ->
        :no_conflict
    end
  end

  def take_name(a) do
    receive do: (:go -> :ok)

    case :global.register_name(:n, self(), &__MODULE__.hold/3) do
      :yes -> :yes
      :no -> send(a, :taken)
    end
  end

  # ---- for real nodes: which of the two the name server of the third
  # node gets first, the nodedown of the first node or the report of the
  # same cut that the second node passes on. The many monitors make the
  # nodedown late: how many it takes is up to the machine, so there are
  # three functions, and the test goes from one to the next.
  def report_cuts(_b, c) do
    receive do: (:armed -> :ok)
    true = Node.disconnect(node(c))
    receive do: (:never -> :ok)
  end

  def report_passes(_a, _c), do: :ok

  def report_first(a, _b), do: report_first_of(a, 300_000)
  def report_first_1m(a, _b), do: report_first_of(a, 1_000_000)
  def report_first_3m(a, _b), do: report_first_of(a, 3_000_000)

  defp report_first_of(a, monitors) do
    me = self()
    gone = node(a)

    spawn(fn ->
      for _ <- 1..monitors, do: Process.monitor(a)
      send(me, :monitors)
      receive do: (:never -> :ok)
    end)

    receive do: (:monitors -> :ok)
    :erlang.trace(Process.whereis(:global_name_server), true, [:receive])
    send(a, :armed)

    receive do
      {:trace, _, :receive, {:nodedown, ^gone, _}} -> :nodedown
      {:trace, _, :receive, {:lost_connection, ^gone, _, _, _}} -> :report
    end
  end
end

defmodule Fix.GlobalRaces.Srv do
  use GenServer
  def init(:ok), do: {:ok, nil}
  def init(:stop), do: {:stop, :no}
end

defmodule Fix.GlobalRaces.Sm do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(:ok), do: {:ok, :on, nil}
  def handle_event(_, _, _, _), do: :keep_state_and_data
end

defmodule Fix.GlobalRaces.Held do
  import Fix.GlobalRaces, only: [second2: 1]

  # first2 and second2, and the names are exchanged only when both have
  # registered: until then the process of :global that does it (its locker)
  # is suspended on both nodes. (Only on real nodes.)
  #
  # The first registers when its name server has forgotten the second node.
  # Before that (its nodedown is handled late) the registration goes to the
  # second node as well, which has the name then and refuses its own: the
  # model's other end, {:yes, :no}. With 300,000 monitors that make the
  # nodedown late, real nodes gave it in most runs, on OTP 27, 28 and 29.
  def first2_held(b) do
    receive do: (:held -> :ok)
    locker = :global.get_locker()
    true = :erlang.suspend_process(locker)
    true = Node.disconnect(node(b))
    forgotten(node(b))
    r = :global.register_name(:n, self())
    send(b, :go)
    receive do: (:registered -> :ok)
    true = :erlang.resume_process(locker)
    r
  end

  def second2_held(a) do
    locker = :global.get_locker()
    true = :erlang.suspend_process(locker)
    send(a, :held)
    r = second2(a)
    send(a, :registered)
    true = :erlang.resume_process(locker)
    r
  end

  # (without a limit: the harness has one, and says where it waited)
  defp forgotten(other) do
    if other in :gen_server.call(:global_name_server, :get_known, :infinity) do
      Process.sleep(1)
      forgotten(other)
    end
  end
end
