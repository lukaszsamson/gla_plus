# Controls of step 127 (test/step127_fewer_deliveries_test.exs): a send
# to another node, a look at the nodes and the taking of a message go
# before all other steps where no other process of the node can run. In
# each scenario here an end of a run would be lost if such a step went
# first where it must not. Every function is given the pids of the other
# two processes, in the order alice, bob, carol.
defmodule Fix.FewerDeliveries do
  defp take(time) do
    receive do
      {:m, k} -> k
      :tick -> :tick
    after
      time -> :none
    end
  end

  # ---- a message and a link that the receiver cuts: before, behind it
  # (over a link made again), or lost with it
  def sends(_b, c) do
    send(c, {:m, 1})
    :sent
  end

  def cuts_takes(a, _b) do
    Node.disconnect(node(a))
    got = take(10)
    {got, length(Node.list())}
  end

  # ---- the sender cuts the link itself, behind its message: no step of
  # another is in between
  def sends_cuts(_b, c) do
    send(c, {:m, 1})
    Node.disconnect(node(c))
    :cut
  end

  def takes(_a, _b), do: take(10)

  # ---- the nodes a process sees, beside a cut
  def looks(_b, _c), do: length(Node.list())

  def subscribes(_b, _c) do
    :net_kernel.monitor_nodes(true)

    receive do
      {:nodedown, _} -> :down
    after
      10 -> :none
    end
  end

  def cuts(a, _b), do: Node.disconnect(node(a))

  # ---- the node that returns noproc also sends an ordinary message
  def watches_name(a, _b) do
    ref = Process.monitor({:missing, node(a)})

    receive do
      {:DOWN, ^ref, _, _, :noproc} -> :noproc
      {:m, 1} -> :message
    end
  end

  # ---- a timer of no time and a message from another node
  def ticks(_a, _b) do
    Process.send_after(self(), :tick, 0)
    {take(10), take(10)}
  end

  # ... and a timer whose time comes at the moment of the send
  def sends_later(_b, c) do
    Process.sleep(10)
    send(c, {:m, 1})
    :sent
  end

  def ticks_later(_a, _b) do
    Process.send_after(self(), :tick, 10)
    {take(20), take(20)}
  end

  # ---- the link goes because the sender's node stops; nothing here cuts
  # a link by itself
  def stops(a, _c), do: GlaPlus.Node.stop(node(a))

  # ---- a pg scope hears of a member's end when nothing is on its way
  def forgets(_a, _b) do
    {:ok, _} = :pg.start_link(:sc)

    member =
      spawn(fn ->
        receive do
          :never -> :ok
        end
      end)

    :pg.join(:sc, :g, member)
    Process.exit(member, :kill)
    left = length(:pg.get_members(:sc, :g))
    {left, take(0)}
  end

  # ---- two senders, one of them twice, and a receiver that looks for an
  # even number first
  def sends_two(_b, c) do
    send(c, {:m, 1})
    send(c, {:m, 2})
    :sent
  end

  def sends_four(_a, c) do
    send(c, {:m, 4})
    :sent
  end

  def picks(_a, _b) do
    first =
      receive do
        {:m, k} when rem(k, 2) == 0 -> k
      after
        0 -> :none
      end

    {first, take(10), take(10), take(10)}
  end

  # ---- a name that goes from one process to another of its node (bob
  # and carol) while messages to it are sent
  def sends_names(b, _c) do
    to = {:gla_box, node(b)}
    send(to, {:m, 1})
    send(to, {:m, 2})
    :sent
  end

  def had_name(_a, c) do
    Process.register(self(), :gla_box)
    one = take(0)
    Process.unregister(:gla_box)
    send(c, :yours)
    {one, take(10)}
  end

  def gets_name(_a, _b) do
    receive do
      :yours -> Process.register(self(), :gla_box)
    end

    {take(10), take(0)}
  end

  # ---- the sender ends, or is ended by a process of its node
  def sends_dies(_b, c) do
    send(c, {:m, 1})
    exit(:boom)
  end

  def watches_takes(a, _b) do
    ref = Process.monitor(a)

    down =
      receive do
        {:DOWN, ^ref, _, _, why} -> why
      end

    {down, take(0)}
  end

  def kills(a, _c), do: Process.exit(a, :kill)

  def idle(_, _), do: :idle

  # ---- a message for a process that ends, and then its watcher cuts the
  # link: sent behind the cut, the message makes the link again although
  # nobody is there to get it
  def sends_looks(_b, c) do
    send(c, {:m, 1})
    Process.sleep(10)
    length(Node.list())
  end

  def watches_cuts(a, c) do
    ref = Process.monitor(c)
    send(c, :watched)

    receive do
      {:DOWN, ^ref, _, _, _} -> Node.disconnect(node(a))
    end
  end

  def ends(_a, _b) do
    receive do
      :watched -> exit(:boom)
    end
  end

  # ---- a server that passes on what it gets from two nodes
  def tells(server, _) do
    send(server, {:pass, 1})
    send(server, {:pass, 2})
    take(10)
  end
end

defmodule Fix.FewerDeliveries.Passes do
  use GenServer
  def init(to), do: {:ok, {to, []}}

  def handle_info({:pass, k}, {to, seen}) do
    send(to, {:m, [k | seen]})
    {:noreply, {to, [k | seen]}}
  end
end
