# Controls of step 110 (test/step110_node_steps_test.exs): scenarios in
# which a step taken before all others, if it were the wrong one, would
# lose an end of a run. Three nodes, a process on each; every function
# is given the pids of the other two, in the order of the nodes.
defmodule Fix.NodeSteps110 do
  # what is in the mailbox now, without waiting
  defp poll do
    receive do
      {:put, who} -> who
    after
      0 -> :none
    end
  end

  # ---- two senders on two nodes, one mailbox. The receiver takes one
  # message, makes a reference, looks once without waiting and, if
  # nothing was there, waits for the other.
  def taker(_b, _c) do
    first =
      receive do
        {:put, who} -> who
      end

    _ = make_ref()
    early = poll()

    second =
      if early == :none do
        receive do
          {:put, who} -> who
        end
      else
        early
      end

    {first, early, second}
  end

  def puts_b(a, _c), do: put(a, :b)
  def puts_c(a, _b), do: put(a, :c)

  defp put(a, who) do
    send(a, {:put, who})
    :sent
  end

  # ---- a message on its way when the link goes: it arrives or is lost.
  # (b does things of its own first, so that the message is on its way
  # to a process that is not waiting.)
  def cutter(b, _c) do
    send(b, {:put, :a})
    Node.disconnect(node(b))
    :cut
  end

  def cut_off(_a, _c) do
    _ = make_ref()
    _ = make_ref()

    receive do
      {:put, who} -> {:got, who}
    after
      1_000 -> :lost
    end
  end

  # ---- a message on its way when the receiver's node stops. b, if the
  # message arrives, tells c before its node is gone.
  def stopper(b, _c) do
    send(b, {:put, :a})
    GlaPlus.Node.stop(node(b))
    :stopped
  end

  def passes_on(_a, c) do
    receive do
      {:put, who} -> send(c, {:put, who})
    end

    :passed
  end

  def told_or_not(_a, _b) do
    receive do
      {:put, who} -> {:told, who}
    after
      1_000 -> :not_told
    end
  end

  # ---- an answer that races a receive that does not wait: a asks b,
  # makes a reference and looks twice.
  def asker(b, _c) do
    send(b, {:ask, self()})
    _ = make_ref()
    one = poll()
    _ = make_ref()
    {one, poll()}
  end

  def answerer(_a, _c) do
    receive do
      {:ask, from} -> send(from, {:put, :b})
    end

    :answered
  end

  # ---- three nodes: a tells b and then c twice; b, told, tells c. c
  # takes three messages. Those of a keep their order; b's comes
  # anywhere.
  def tells_both(b, c) do
    send(b, {:put, :a0})
    send(c, {:put, :a1})
    send(c, {:put, :a2})
    :told
  end

  def forwards(_a, c) do
    receive do
      {:put, :a0} -> send(c, {:put, :b})
    end

    :forwarded
  end

  def takes_three(_a, _b) do
    one = take()
    _ = make_ref()
    two = take()
    _ = make_ref()
    {one, two, take()}
  end

  defp take do
    receive do
      {:put, who} -> who
    end
  end

  # ---- a client whose wait for a server of its own node is ended by
  # the server's end, not by its answer: b tells the server to stop.
  # (as Group's local_request/3 waits: a monitor and a receive)
  def waits_for_server(b, _c) do
    {:ok, server} = GenServer.start(Fix.NodeSteps110.Server, [])
    send(b, {:server, server})
    ref = Process.monitor(server)
    send(server, {:ask, self(), ref})

    receive do
      {:answer, ^ref} ->
        Process.demonitor(ref, [:flush])
        :answered

      {:DOWN, ^ref, :process, _pid, reason} ->
        {:down, reason}
    end
  end

  # the same with GenServer.call/2
  def calls_server(b, _c) do
    {:ok, server} = GenServer.start(Fix.NodeSteps110.Server, [])
    send(b, {:server, server})

    try do
      GenServer.call(server, :ask)
    catch
      :exit, {reason, _call} -> {:down, reason}
    end
  end

  def stops_server(_a, _c) do
    receive do
      {:server, server} -> send(server, :stop)
    end

    :sent
  end

  # Is a process linked to this one? Process.info(self(), :links) is no
  # call of the kernel: it is read in the step that ends in whatever
  # comes next (Process.whereis/1 would be a step of its own here).
  defp linked?, do: Process.info(self(), :links) != {:links, []}

  # a process of the caller's node that, told to go, says so, links
  # itself to the caller, says what it is asked to and stays
  defp links_itself(me, said) do
    spawn(fn ->
      receive do
        :go -> :ok
      end

      send(me, :going)
      Process.link(me)
      send(me, said)

      receive do
        :stay -> :ok
      end
    end)
  end

  # ---- a receive that does not wait, beside a process of its own node
  # that links itself to it and then sends: what the first reads of its
  # links and whether the message was there. "No link, but the message"
  # is one of the ends.
  def looks_beside(_b, _c) do
    pid = links_itself(self(), {:put, :beside})
    send(pid, :go)
    linked = linked?()
    {linked, poll()}
  end

  # ---- the start of a sleep, beside a process of its own node that
  # links itself to the sleeper: what the code before the sleep reads of
  # its links (in a step of its own since step 215) is true in the runs
  # where the other was first.
  def sleeps_beside(_b, _c) do
    pid = links_itself(self(), :linked)
    send(pid, :go)
    linked = linked?()
    Process.sleep(10)

    receive do
      :linked -> linked
    end
  end

  # ---- the start of a sleep after an :ets.new/2 that finds the name taken.
  # Without shared_ets that look at a name is no step of its own, and the
  # process that has the name can give it up.
  def takes_beside(b, _c) do
    receive do
      :go -> :ok
    end

    send(b, :went)
    taken = taken?()
    Process.sleep(10)
    taken
  end

  defp taken? do
    :ets.new(:gla_step110, [:named_table])
    false
  rescue
    ArgumentError -> true
  end

  def gives_up(a, _c) do
    :ets.new(:gla_step110, [:named_table])
    send(a, :go)
    :ets.delete(:gla_step110)
  end

  # ---- a sleep beside a server of its own node that is idle and is told
  # something by another node at the moment the sleep ends
  def sleeps_then_asks(b, _c) do
    {:ok, server} = GenServer.start(Fix.NodeSteps110.Server, [])
    send(b, {:server, server})
    Process.sleep(10)
    GenServer.call(server, :state)
  end

  def tells_server_later(_a, _c) do
    receive do
      {:server, server} ->
        Process.sleep(10)
        send(server, {:set, :told})
    end

    :sent
  end

  # ---- a message sent at the moment a receive's time has come: it is
  # taken or the receive gives up (cut_off/2 is the receiver)
  def sends_late(b, _c) do
    Process.sleep(1_000)
    send(b, {:put, :a})
    :sent
  end

  # ---- a receive that does not wait, whose process read its links in
  # the step before: Bob (of Alice's node) links himself to her, tells
  # her and ends; Carol (of another node) hears of his end and tells
  # Alice. "The link and the message" is one of the ends: Alice read
  # while Bob was there, and Carol's message came before Alice looked.
  # With the receive's giving up before all others (step 110, withdrawn)
  # that end was lost: Bob was no more when the receive began, so Alice
  # was alone on her node, but she had not been when she read.
  def polls_linked(_b, _c) do
    receive do
      :ready -> :ok
    end

    linked = linked?()
    {linked, poll()}
  end

  def links_and_ends(a, _c) do
    Process.link(a)
    send(a, :ready)
    :ok
  end

  def relays_end(a, b) do
    ref = Process.monitor(b)

    receive do
      {:DOWN, ^ref, :process, _, _} -> send(a, {:put, :c})
    end

    :ok
  end

  # (step 120) the same with Carol's monitor made while Bob is there: a
  # monitor of a process of another node that is gone is a signal to
  # that node, and with one the steps are checked apart
  def links_and_ends_watched(a, _c) do
    receive do
      :watching -> :ok
    end

    Process.link(a)
    send(a, :ready)
    :ok
  end

  def relays_end_watching(a, b) do
    ref = Process.monitor(b)
    send(b, :watching)

    receive do
      {:DOWN, ^ref, :process, _, _} -> send(a, {:put, :c})
    end

    :ok
  end

  def idle(_a, _b), do: :idle
end

defmodule Fix.NodeSteps110.Server do
  use GenServer
  def init(_), do: {:ok, :started}

  def handle_call(:ask, _from, state), do: {:reply, :answered, state}
  def handle_call(:state, _from, state), do: {:reply, state, state}
  def handle_info({:set, value}, _state), do: {:noreply, value}

  def handle_info({:ask, from, ref}, state) do
    send(from, {:answer, ref})
    {:noreply, state}
  end

  def handle_info(:stop, state), do: {:stop, :shutdown, state}
end
