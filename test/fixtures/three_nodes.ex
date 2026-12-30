# Three nodes (test/step96_three_nodes_test.exs): a client on each of the
# nodes a, b and c, given the pids of the two others in the order of the
# nodes (a: b and c, b: a and c, c: a and b).
defmodule Fix.ThreeNodes do
  # (for real nodes only: test/fixtures/late_nodedown.ex)
  @compile {:no_warn_undefined, Fix.LateNodedown}

  # ---- messages around the ring a -> b -> c -> a
  def ring_a(b, _c) do
    send(b, {:hop, [:a]})
    receive do: ({:hop, path} -> path)
  end

  def ring_b(_a, c) do
    receive do: ({:hop, path} -> send(c, {:hop, [:b | path]}))
    :passed
  end

  def ring_c(a, _b) do
    receive do: ({:hop, path} -> send(a, {:hop, [:c | path]}))
    :passed
  end

  # ---- who a node is connected to
  def peers(_x, _y), do: Enum.sort(Node.list())

  # ---- the link a - c goes and comes back; b is told nothing
  def breaker_heals(b, c) do
    :ok = :net_kernel.monitor_nodes(true)
    receive do: (:ready -> :ok)
    receive do: (:ready -> :ok)
    true = Node.disconnect(node(c))
    down = receive do: ({:nodedown, n} -> n)
    apart = Node.list()
    true = Node.connect(node(c))
    up = receive do: ({:nodeup, n} -> n)
    send(b, :done)
    {down, apart, up, Enum.sort(Node.list())}
  end

  def breaker_waits(b, c) do
    :ok = :net_kernel.monitor_nodes(true)
    receive do: (:ready -> :ok)
    receive do: (:ready -> :ok)
    true = Node.disconnect(node(c))
    down = receive do: ({:nodedown, n} -> n)
    up = receive do: ({:nodeup, n} -> n)
    send(b, :done)
    {down, up, Enum.sort(Node.list())}
  end

  def bystander(a, _c) do
    :ok = :net_kernel.monitor_nodes(true)
    send(a, :ready)
    receive do: (:done -> :ok)

    told =
      receive do
        m -> {:got, m}
      after
        0 -> :nothing
      end

    {told, Enum.sort(Node.list())}
  end

  def watcher(a, _b) do
    :ok = :net_kernel.monitor_nodes(true)
    send(a, :ready)
    down = receive do: ({:nodedown, n} -> n)
    up = receive do: ({:nodeup, n} -> n)
    {down, up}
  end

  def watcher_heals(a, _b) do
    :ok = :net_kernel.monitor_nodes(true)
    send(a, :ready)
    down = receive do: ({:nodedown, n} -> n)
    true = Node.connect(node(a))
    up = receive do: ({:nodeup, n} -> n)
    {down, up}
  end

  # ... or a message over the link that is gone (the nodes connect by
  # themselves)
  def breaker_sends(b, c) do
    :ok = :net_kernel.monitor_nodes(true)
    receive do: (:ready -> :ok)
    receive do: (:ready -> :ok)
    true = Node.disconnect(node(c))
    down = receive do: ({:nodedown, n} -> n)
    send(c, :again)
    up = receive do: ({:nodeup, n} -> n)
    send(b, :done)
    {down, up, Enum.sort(Node.list())}
  end

  def watcher_hears(a, _b) do
    :ok = :net_kernel.monitor_nodes(true)
    send(a, :ready)
    down = receive do: ({:nodedown, n} -> n)
    up = receive do: ({:nodeup, n} -> n)
    {down, up, receive(do: (:again -> :again))}
  end

  # ---- b leaves both and comes back, to one and then to the other
  def hermit_a_first(a, c), do: hermit(a, c, a, c)
  def hermit_c_first(a, c), do: hermit(a, c, c, a)

  defp hermit(a, c, first, second) do
    :ok = :net_kernel.monitor_nodes(true)
    receive do: (:ready -> :ok)
    receive do: (:ready -> :ok)
    true = Node.disconnect(node(a))
    true = Node.disconnect(node(c))
    downs = [receive(do: ({:nodedown, n} -> n)), receive(do: ({:nodedown, n} -> n))]
    alone = Node.list()
    true = Node.connect(node(first))
    up1 = receive do: ({:nodeup, n} -> n)
    half = Node.list()
    true = Node.connect(node(second))
    up2 = receive do: ({:nodeup, n} -> n)
    {Enum.sort(downs), alone, up1, half, up2, Enum.sort(Node.list())}
  end

  def neighbour_a(b, _c), do: neighbour(b)
  def neighbour_c(_a, b), do: neighbour(b)

  defp neighbour(b) do
    :ok = :net_kernel.monitor_nodes(true)
    send(b, :ready)
    down = receive do: ({:nodedown, n} -> n)
    up = receive do: ({:nodeup, n} -> n)
    {down, up, Enum.sort(Node.list())}
  end

  # ---- a and c have no link and get none (auto_connect: false); b relays
  def far_a(b, c) do
    send(c, :direct)
    ref = Process.monitor(c)
    why = receive do: ({:DOWN, ^ref, :process, ^c, reason} -> reason)
    send(b, {:relay, c, {:by_b, self()}})
    got = receive do: (m -> m)
    {why, got, Node.list()}
  end

  def relay(_a, _c) do
    receive do: ({:relay, to, m} -> send(to, m))
    receive do: ({:relay, to, m} -> send(to, m))
    Enum.sort(Node.list())
  end

  def far_c(_a, b) do
    {:by_b, from} = receive do: (m -> m)
    send(from, :direct_answer)
    send(b, {:relay, from, :answer_by_b})

    more =
      receive do
        m -> {:also, m}
      after
        0 -> :nothing
      end

    {:by_b, more, Node.list()}
  end

  # ---- no link and none made: a monitor, a link, a node monitor, a name
  def apart_a(_b, c) do
    Process.flag(:trap_exit, true)
    ref = Process.monitor(c)
    mon = receive do: ({:DOWN, ^ref, :process, ^c, reason} -> reason)
    ref2 = Process.monitor({:far, node(c)})

    named =
      receive do: ({:DOWN, ^ref2, :process, obj, reason} -> {obj == {:far, node(c)}, reason})

    true = Process.link(c)
    link = receive do: ({:EXIT, ^c, reason} -> reason)
    true = Node.monitor(node(c), true)
    nodedown = receive do: ({:nodedown, n} -> n)
    send({:far, node(c)}, :lost)
    send(c, :lost)
    before = Node.list()
    true = Node.connect(node(c))
    send(c, :found)
    {mon, named, link, nodedown, before, Enum.sort(Node.list())}
  end

  def apart_b(_a, _c), do: Enum.sort(Node.list())

  def apart_c(_a, _b) do
    true = Process.register(self(), :far)
    receive do: (m -> m)
  end

  # ---- a link goes: the monitors, links and node monitors over it end,
  # those over the other link stay. (c has heard of the link to it: a
  # link between nodes that goes before that tells c nothing, step 128.)
  def cut_a(b, c) do
    Process.flag(:trap_exit, true)
    receive do: (:ready -> :ok)
    mb = Process.monitor(b)
    mc = Process.monitor(c)
    true = Process.link(b)
    true = Process.link(c)
    true = Node.monitor(node(b), true)
    true = Node.monitor(node(c), true)
    send(c, :linked)
    receive do: (:heard -> :ok)
    true = Node.disconnect(node(c))
    down = receive do: ({:DOWN, ^mc, :process, ^c, reason} -> reason)
    exit = receive do: ({:EXIT, ^c, reason} -> reason)
    node = receive do: ({:nodedown, n} -> n)

    rest =
      receive do
        m -> {:got, m}
      after
        0 -> :nothing
      end

    send(b, :finish)
    true = Process.demonitor(mb)
    {down, exit, node, rest, Node.list()}
  end

  def cut_b(_a, _c) do
    receive do: (:finish -> :ok)
    Enum.sort(Node.list())
  end

  def cut_c(a, _b) do
    Process.flag(:trap_exit, true)
    ref = Process.monitor(a)
    send(a, :ready)
    receive do: (:linked -> send(a, :heard))
    exit = receive do: ({:EXIT, ^a, reason} -> reason)
    down = receive do: ({:DOWN, ^ref, :process, ^a, reason} -> reason)
    {exit, down, Node.list()}
  end

  # ... a link to a process of another node that is gone: noproc
  def link_dead_a(_b, _c) do
    Process.flag(:trap_exit, true)
    dead = receive do: ({:dead, pid} -> pid)
    true = Process.link(dead)
    receive do: ({:EXIT, ^dead, why} -> why)
  end

  def link_dead_c(a, _b) do
    {pid, ref} = spawn_monitor(fn -> :ok end)
    receive do: ({:DOWN, ^ref, :process, ^pid, _} -> :ok)
    send(a, {:dead, pid})
    :sent
  end

  # ... and a linked process that does not trap exits ends with it
  def cut_plain_a(_b, c) do
    receive do: (:ready -> :ok)
    receive do: (:ready -> :ok)
    true = Process.link(c)
    send(c, :linked)
    receive do: (:never -> :ok)
  end

  def cut_plain_b(a, _c) do
    ref = Process.monitor(a)
    send(a, :ready)
    why = receive do: ({:DOWN, ^ref, :process, ^a, reason} -> reason)
    {why, Enum.sort(Node.list())}
  end

  def cut_plain_c(a, _b) do
    Process.flag(:trap_exit, true)
    send(a, :ready)
    receive do: (:linked -> :ok)
    true = Node.disconnect(node(a))
    receive do: ({:EXIT, ^a, reason} -> reason)
  end

  # ---- :pg, a scope on every node: b and c are members; a loses c's
  # membership with the link and has it again with it, b sees c throughout
  def pg_a(b, c) do
    {:ok, _} = :pg.start_link(:team)
    pg_wait([b, c])
    true = Node.disconnect(node(c))
    pg_wait([b])
    send(b, :apart)
    receive do: (:seen -> :ok)
    true = Node.connect(node(c))
    pg_wait([b, c])
    :all
  end

  def pg_b(a, c) do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :workers, self())
    pg_wait([self(), c])
    receive do: (:apart -> :ok)
    seen = Enum.sort(:pg.get_members(:team, :workers)) == Enum.sort([self(), c])
    send(a, :seen)
    seen
  end

  def pg_c(_a, b) do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :workers, self())
    pg_wait([self(), b])
    :pg.get_local_members(:team, :workers) == [self()]
  end

  defp pg_wait(pids) do
    if Enum.sort(:pg.get_members(:team, :workers)) != Enum.sort(pids), do: pg_wait(pids)
  end

  # ... and with no link between a and c, a never has c's membership: b
  # does not pass it on
  def pg_far_a(b, _c) do
    {:ok, _} = :pg.start_link(:team)
    pg_wait([b])
    send(b, :ask)
    receive do: (:both -> :ok)
    :pg.get_members(:team, :workers) == [b]
  end

  def pg_far_b(a, c) do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :workers, self())
    receive do: (:ask -> :ok)
    pg_wait([self(), c])
    send(a, :both)
    :both
  end

  def pg_far_c(_a, b) do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :workers, self())
    pg_wait([self(), b])
    :both
  end

  # ---- global names and locks
  def global_name(_x, _y), do: :global.register_name(:one, self())
  def global_lock(_x, _y), do: :global.set_lock({:res, self()}, [node()], 0)
  def global_sync(_, _), do: :global.sync()
  def global_cut(b, _), do: Node.disconnect(node(b))

  # for real nodes: what each node is connected to when the reports of
  # the cut are done
  def global_cut_links(b, c) do
    true = Node.disconnect(node(b))
    links_after(b, c)
  end

  # What a node is connected to when the nodes are done: the third node is
  # told of the cut and leaves one of the two at least, both ends of a link
  # say that it is there, and nothing has changed for a second. Each node
  # writes its links to a file, since a message would connect the nodes
  # again. Until then they go on looking: the harness has the limit, and the
  # test says what each of them saw last.
  def links_after(x, y) do
    nodes = [node(), node(x), node(y)]
    settled(nodes, links_of(nodes), 0)
  end

  defp settled(nodes, before, quiet) do
    Process.sleep(50)
    links = links_of(nodes)
    ends = for {n, to} <- links, to != nil, m <- to, do: {n, m}

    done =
      Enum.all?(links, fn {_, to} -> to != nil end) and length(ends) <= 2 and
        Enum.all?(ends, fn {n, m} -> {m, n} in ends end)

    cond do
      links != before or not done -> settled(nodes, links, 0)
      quiet == 20 -> Enum.sort(Node.list())
      true -> settled(nodes, links, quiet + 1)
    end
  end

  defp links_of(nodes) do
    file = links_file(node())
    File.write!(file <> "_new", :erlang.term_to_binary(Enum.sort(Node.list())))
    File.rename!(file <> "_new", file)

    for n <- nodes do
      case File.read(links_file(n)) do
        {:ok, binary} -> {n, :erlang.binary_to_term(binary)}
        _ -> {n, nil}
      end
    end
  end

  defp links_file(node),
    do: Path.join(Path.dirname(to_string(:code.which(__MODULE__))), "links_of_#{node}")

  def separate(view), do: view.links == []
  def with_a(view), do: view.links == [{:a, :c}]
  def with_b(view), do: view.links == [{:b, :c}]
  def partitioned(view), do: separate(view) or with_a(view) or with_b(view)
  def healed(view), do: view.connected

  # (false for the end in which these are the results: a search that
  # finds it shows that the model has it)
  def not_end(view, alice, bob, carol) do
    view.result != %{alice: {:ok, alice}, bob: {:ok, bob}, carol: {:ok, carol}}
  end

  def global_third(a, _) do
    :yes = :global.register_name(:third, self())
    send(a, :registered)
    :ok
  end

  def global_rejoin(b, c) do
    receive do: (:registered -> :ok)
    true = Node.disconnect(node(b))
    :ok = :global.sync()
    true = Node.connect(node(b))
    :ok = :global.sync()
    owner = :global.whereis_name(:third)
    {owner == c, node(c) in Node.list()}
  end

  def global_break(b, _) do
    receive do: (:watching -> :ok)
    Node.disconnect(node(b))
  end

  def global_watch(a, _) do
    :ok = :net_kernel.monitor_nodes(true)
    send(a, :watching)
    receive do: ({:nodedown, n} -> n)
  end

  def global_incumbent(b, _) do
    :yes = :global.register_name(:team, self(), &:global.random_notify_name/3)
    send(b, :registered)
    receive do: (:ready -> :ok)
    true = Node.disconnect(node(b))
    :ok
  end

  def global_challenger(a, c) do
    receive do: (:registered -> :ok)
    send(a, :ready)
    await_removal()

    # `:no` when this registration connected the nodes again (the name
    # server still listed the other node) and the name came back first
    if :global.register_name(:team, self(), &:global.random_notify_name/3) == :yes do
      true = Node.connect(node(a))
      :ok = :global.sync()
      receive do: ({:global_name_conflict, :team} -> :ok)
    end

    true = Node.connect(node(c))
    :ok = :global.sync()
    send(c, :check)
    :global.whereis_name(:team) == a
  end

  defp await_removal do
    if :global.whereis_name(:team) != :undefined, do: await_removal()
  end

  # for real nodes: as Fix.Plan.late_partition_challenger/1
  def late_challenger(a, c) do
    keeper = late_nodedown(a, c)
    me = self()
    helper = spawn(fn -> let_go(me, a, 0) end)
    result = global_challenger(a, c)
    send(helper, :finished)
    how = receive do: ({:late, how} -> how)
    if Fix.LateNodedown.hit?(keeper), do: {how, result}, else: {:missed, :nodedown}
  end

  # (the same, and nobody lets the challenger go)
  def kept_challenger(a, c) do
    keeper = late_nodedown(a, c)
    result = global_challenger(a, c)
    if Fix.LateNodedown.hit?(keeper), do: result, else: {:missed, :nodedown}
  end

  # (when the incumbent's registration is over, of which the challenger is
  # still to hear)
  defp late_nodedown(a, c) do
    receive do: (:registered -> :ok)
    keeper = Fix.LateNodedown.hold(node(a), node(c))
    send(self(), :registered)
    keeper
  end

  # The challenger is stuck when it waits for the conflict and both nodes
  # have it under the name: nobody has a conflict to tell it of. (For a
  # second, since a message can be there that it has not taken yet.)
  defp let_go(me, a, times) do
    receive do
      :finished -> send(me, {:late, :finished})
    after
      50 ->
        cond do
          not stuck?(me, a) ->
            let_go(me, a, 0)

          times < 20 ->
            let_go(me, a, times + 1)

          true ->
            send(me, {:global_name_conflict, :team})
            receive do: (:finished -> :ok)
            send(me, {:late, :stuck})
        end
    end
  end

  defp stuck?(me, a) do
    Process.info(me, [:status, :current_function]) ==
      [status: :waiting, current_function: {__MODULE__, :global_challenger, 2}] and
      :global.whereis_name(:team) == me and
      :erpc.call(node(a), :global, :whereis_name, [:team]) == me
  catch
    # (the link went meanwhile)
    :error, {:erpc, _} -> false
  end

  def global_witness(a, _) do
    receive do: (:check -> :ok)
    :ok = :global.sync()
    :global.whereis_name(:team) == a
  end

  def global_owner(b, c) do
    :yes = :global.register_name(:one, self())
    send(b, :registered)
    send(c, :registered)
    :ok
  end

  def global_lookup(a, _) do
    receive do: (:registered -> :ok)
    {:global.whereis_name(:one) == a, :global.register_name(:one, self())}
  end

  def global_trans(b, c) do
    :global.trans({:res, self()}, fn ->
      send(b, :held)
      send(c, :held)
      receive do: (:tried -> :ok)
      receive do: (:tried -> :ok)
    end)
  end

  def global_try(a, _) do
    receive do: (:held -> :ok)
    answer = global_lock(nil, nil)
    send(a, :tried)
    answer
  end

  def global_hold(a, _) do
    true = global_lock(nil, nil)
    send(a, :held)
    :ok
  end

  def global_rollback(b, c) do
    receive do: (:held -> :ok)
    false = :global.set_lock({:res, self()}, [node(), node(b), node(c)], 0)
    :global.set_lock({:res, :next}, [node(), node(c)], 0)
  end

  def global_apart(b, c) do
    id = {:res, self()}
    nodes = [node(), node(b), node(c)]
    true = :global.set_lock(id, nodes, 0)
    true = :global.del_lock(id, nodes)
    Node.list()
  end

  def global_cut_holder(a, _) do
    true = global_lock(nil, nil)
    send(a, :held)
    receive do: (:request -> :ok)
    Node.disconnect(node(a))
    :ok
  end

  def global_lost(b, c) do
    receive do: (:held -> :ok)
    send(b, :request)
    won = :global.set_lock({:res, self()}, [node(b), node(c)], 0)
    free = :global.set_lock({:res, :next}, [node(c)], 0)
    {won, free}
  end

  def global_keep(b, c) do
    true = :global.set_lock({:res, self()}, [node(c)], 0)
    true = Node.disconnect(node(b))
    send(c, :held)
    :ok
  end

  def idle(_x, _y), do: :ok
  def kills(x, _y), do: Process.exit(x, :kill)
  def stops(x, _y), do: GenServer.stop(x)
  def calls(x, _y), do: GenServer.call(x, :ping)

  def not_separate(view), do: view.links != []
end
