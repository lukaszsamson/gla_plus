defmodule Fix.RemoteStop.Server do
  use GenServer

  def init(owner), do: {:ok, owner}

  # (this and the end take 800 ms each, and the stop has 1200)
  def handle_info(:work, :slow) do
    Process.sleep(800)
    {:noreply, :slow}
  end

  def handle_info(:block, owner) do
    send(owner, :blocked)
    receive do: (:go -> {:noreply, owner})
  end

  # ends with the reason a stop asks for, before it gets to that request
  def handle_info(:die, :mute) do
    # (the stop request has to be in the mailbox: after the end the caller
    # would find nobody, noproc)
    await_request()
    {:stop, :shutdown, :mute}
  end

  # (400 ms on the model's clock: the request is there when time passes)
  defp await_request do
    cond do
      node() in [:left, :right] -> Process.sleep(400)
      Process.info(self(), :message_queue_len) == {:message_queue_len, 0} -> await_again()
      true -> :ok
    end
  end

  defp await_again do
    Process.sleep(5)
    await_request()
  end

  def terminate(_, :mute), do: :ok
  def terminate(:shutdown, :slow), do: Process.sleep(800)

  def terminate(:shutdown, {:cut, alice}) do
    Node.disconnect(node(alice))
    :ok
  end

  def terminate(reason, owner) do
    send(owner, {:terminated, reason})
    :ok
  end
end

defmodule Fix.RemoteStop do
  def serve(alice) do
    {:ok, worker} = GenServer.start(Fix.RemoteStop.Server, self(), name: :worker)
    ref = Process.monitor(worker)
    send(alice, {:ready, worker})
    receive do: ({:terminated, :shutdown} -> :ok)
    receive do: ({:DOWN, ^ref, _, _, reason} -> reason)
  end

  def by_pid(_bob) do
    receive do: ({:ready, worker} -> GenServer.stop(worker, :shutdown))
  end

  def by_name(bob) do
    receive do: ({:ready, _} -> GenServer.stop({:worker, node(bob)}, :shutdown))
  end

  def system(_bob) do
    receive do: ({:ready, worker} -> :sys.terminate(worker, :shutdown, :infinity))
  end

  def cut(alice) do
    {:ok, worker} = GenServer.start(Fix.RemoteStop.Server, {:cut, alice})
    ref = Process.monitor(worker)
    send(alice, {:ready, worker})
    receive do: ({:DOWN, ^ref, _, _, reason} -> reason)
  end

  def lost(_bob) do
    receive do: ({:ready, worker} -> GenServer.stop(worker, :shutdown))
  catch
    :exit, {{{:nodedown, _}, {:sys, :terminate, _}}, {GenServer, :stop, _}} -> :before_reply
    :exit, {:noconnection, {GenServer, :stop, _}} -> :after_reply
  end

  def reconnect(bob) do
    receive do
      {:ready, worker} ->
        true = Node.disconnect(node(bob))
        GenServer.stop(worker, :shutdown)
    end
  end

  def apart(bob) do
    true = Node.disconnect(node(bob))
    GenServer.stop(bob)
  catch
    :exit, {{{:nodedown, _}, {:sys, :terminate, _}}, {GenServer, :stop, _}} -> :down
  end

  def apart_system(bob) do
    true = Node.disconnect(node(bob))
    :sys.terminate({:worker, node(bob)}, :shutdown)
  catch
    :exit, {{:nodedown, _}, {:sys, :terminate, _}} -> :down
  end

  def slow(alice) do
    {:ok, worker} = GenServer.start(Fix.RemoteStop.Server, :slow)
    ref = Process.monitor(worker)
    send(alice, {:ready, worker})
    receive do: ({:DOWN, ^ref, _, _, reason} -> reason)
  end

  def shared_timeout(_bob) do
    worker = receive do: ({:ready, pid} -> pid)
    send(worker, :work)
    GenServer.stop(worker, :shutdown, 1200)
  catch
    :exit, {:timeout, {GenServer, :stop, _}} -> :timeout
  end

  def blocked(alice) do
    {:ok, worker} = GenServer.start(Fix.RemoteStop.Server, self())
    send(worker, :block)
    receive do: (:blocked -> send(alice, {:ready, worker}))
    receive do: ({:terminated, :shutdown} -> :shutdown)
  end

  def timeout(_bob) do
    worker = receive do: ({:ready, pid} -> pid)

    result =
      try do
        GenServer.stop(worker, :shutdown, 50)
      catch
        :exit, {:timeout, {GenServer, :stop, _}} -> :timeout
      end

    ref = Process.monitor(worker)
    send(worker, :go)
    receive do: ({:DOWN, ^ref, _, _, :shutdown} -> :ok)

    receive do
      _ -> :stray
    after
      0 -> result
    end
  end

  def missing_system(bob) do
    :sys.terminate({:absent, node(bob)}, :normal)
  catch
    :exit, {:noproc, {:sys, :terminate, [{:absent, _}, :normal]}} -> :noproc
  end

  def nobody(bob) do
    GenServer.stop({:absent, node(bob)})
  catch
    :exit, {reason, {GenServer, :stop, _}} -> reason
  end

  # The server ends with the reason of the stop without answering it:
  # proc_lib:stop/3 of OTP 28 takes that for success, that of OTP 27 exits
  # with what sys:terminate/3 exited with.
  def dying(alice) do
    {:ok, worker} = GenServer.start(Fix.RemoteStop.Server, :mute)
    ref = Process.monitor(worker)
    send(alice, {:ready, worker})
    receive do: ({:DOWN, ^ref, _, _, reason} -> reason)
  end

  def stop_dying(_bob) do
    worker = receive do: ({:ready, pid} -> pid)
    stop_dying_server(worker)
  end

  def stop_dying_here(_bob) do
    {:ok, worker} = GenServer.start(Fix.RemoteStop.Server, :mute)
    stop_dying_server(worker)
  end

  defp stop_dying_server(worker) do
    send(worker, :die)
    GenServer.stop(worker, :shutdown)
  catch
    :exit, {{:shutdown, {:sys, :terminate, [_, :shutdown, :infinity]}}, {GenServer, :stop, _}} ->
      :sys_terminate_exit
  end

  # The caller gave up (its alias is closed) and cut the link. The server
  # then gets to the stop request and acknowledges it: a send, which makes
  # the link again though nobody takes the message.
  def late_ack(alice) do
    :ok = :net_kernel.monitor_nodes(true)
    {:ok, worker} = GenServer.start(Fix.RemoteStop.Server, self())
    ref = Process.monitor(worker)
    send(worker, :block)
    receive do: (:blocked -> :ok)
    send(alice, {:ready, worker})
    Fix.RemoteStop.Arrived.tell(alice, worker)
    receive do: ({:nodedown, _} -> :ok)
    send(worker, :go)
    receive do: ({:terminated, :shutdown} -> :ok)
    receive do: ({:DOWN, ^ref, _, _, reason} -> reason)
  end

  # (control: the server never gets to the request, and nothing is sent)
  def no_ack(alice) do
    :ok = :net_kernel.monitor_nodes(true)
    {:ok, worker} = GenServer.start(Fix.RemoteStop.Server, self())
    send(worker, :block)
    receive do: (:blocked -> :ok)
    ref = Process.monitor(worker)
    send(alice, {:ready, worker})
    Fix.RemoteStop.Arrived.tell(alice, worker)
    receive do: ({:nodedown, _} -> :ok)
    :erlang.exit(worker, :kill)
    receive do: ({:DOWN, ^ref, _, _, reason} -> reason)
  end

  def give_up_and_cut(bob) do
    worker = receive do: ({:ready, pid} -> pid)

    result =
      try do
        GenServer.stop(worker, :shutdown, 50)
      catch
        :exit, {:timeout, {GenServer, :stop, _}} -> :timeout
      end

    Fix.RemoteStop.Arrived.wait(bob)
    true = Node.disconnect(node(bob))
    await_link()
    {result, Node.list() != []}
  end

  # (the model's nodes have these names, real nodes do not)
  defp model?, do: node() in [:left, :right]

  # For the link that a late answer makes again: 300 ms on the model's
  # clock, which are over when nothing else can happen. Real nodes are
  # looked at until it is there, for two seconds at most.
  defp await_link(looks \\ 200) do
    cond do
      model?() -> Process.sleep(300)
      Node.list() != [] or looks == 0 -> :ok
      true -> Process.sleep(10) && await_link(looks - 1)
    end
  end

  def idle(_alice), do: :ok
  def not_this(view, who, value), do: view.result[who] != {:ok, value}
end

# The supervisor starts the sink first. It must remain available until
# the worker has given it the job during shutdown.
defmodule Fix.RemoteStop.Child do
  use GenServer

  def start_link({name, _} = arg), do: GenServer.start_link(__MODULE__, arg, name: name)

  def init({name, parent}) do
    Process.flag(:trap_exit, true)
    {:ok, {name, parent, []}}
  end

  def handle_call({:take, jobs}, _from, {name, parent, []}),
    do: {:reply, :ok, {name, parent, jobs}}

  def terminate(:shutdown, {:worker, _, jobs}), do: GenServer.call(:sink, {:take, jobs})

  def terminate(:shutdown, {:sink, parent, jobs}) do
    send(parent, {:saved, jobs})
    :ok
  end
end

defmodule Fix.RemoteStop.Tree do
  def serve(alice), do: tree(alice, 5000, self())
  def named(alice), do: tree(alice, 5000, self(), name: :tree)
  def brutal(alice), do: tree(alice, :brutal_kill, self())
  def forward(alice), do: tree(alice, 5000, alice)

  defp tree(alice, shutdown, recipient, opts \\ []) do
    Process.flag(:trap_exit, true)

    children = [
      Supervisor.child_spec({Fix.RemoteStop.Child, {:sink, recipient}}, id: :sink),
      Supervisor.child_spec({Fix.RemoteStop.Child, {:worker, self()}},
        id: :worker,
        shutdown: shutdown
      )
    ]

    {:ok, sup} = Supervisor.start_link(children, [strategy: :one_for_one] ++ opts)
    send(alice, {:ready, sup, Process.whereis(:worker)})
    receive do: ({:EXIT, ^sup, :shutdown} -> :ok)
    receive do: ({:saved, jobs} -> jobs)
  end

  def stop(_bob) do
    receive do
      {:ready, sup, worker} ->
        :ok = GenServer.call(worker, {:take, [:job]})
        :ok = Supervisor.stop(sup, :shutdown)
        [:job]
    end
  end

  # The sink sends to the surviving node. Its last message can still
  # be on its way when the caller sees the supervisor's DOWN.
  def drain(bob) do
    ids = stop(bob)
    jobs = receive do: ({:saved, saved} -> saved)
    :ok = GlaPlus.Node.stop(node(bob))
    {ids, jobs}
  end

  def halt(bob) do
    ids = stop(bob)
    :ok = GlaPlus.Node.stop(node(bob))

    receive do
      {:saved, jobs} -> {ids, jobs}
    after
      0 -> {ids, []}
    end
  end

  def issued(view), do: elem(elem(view.result.alice, 1), 0)
  def received(view), do: elem(elem(view.result.alice, 1), 1)
  def accepted(view), do: elem(view.result.alice, 1)
  def completed(_view), do: []
  def saved(view), do: elem(view.result.bob, 1)
end

# The caller gave up on a request to a busy server, and cuts the link when
# the request is in the server's mailbox, however long that takes.
defmodule Fix.RemoteStop.Arrived do
  def wait(bob) do
    send(bob, :gave_up)
    receive do: (:arrived -> :ok)
  end

  def tell(alice, server) do
    receive do: (:gave_up -> :ok)
    await_request(server)
    send(alice, :arrived)
  end

  # (in the model the request is there when the time of the call is up)
  defp await_request(server) do
    unless node() in [:left, :right] or
             Process.info(server, :message_queue_len) != {:message_queue_len, 0} do
      Process.sleep(1)
      await_request(server)
    end
  end
end

# A server that is busy when a :sys.get_state request arrives: it answers
# after the caller has given up and cut the link.
defmodule Fix.RemoteStop.Busy do
  use GenServer
  def init(owner), do: {:ok, owner}

  def handle_info(:block, owner) do
    send(owner, :blocked)
    receive do: (:go -> {:noreply, owner})
  end
end

defmodule Fix.RemoteStop.State do
  alias Fix.RemoteStop.Busy

  def serve(alice) do
    :ok = :net_kernel.monitor_nodes(true)
    {:ok, pid} = GenServer.start(Busy, self())
    send(pid, :block)
    receive do: (:blocked -> :ok)
    send(alice, {:ready, pid})
    Fix.RemoteStop.Arrived.tell(alice, pid)
    receive do: ({:nodedown, _} -> :ok)
    send(pid, :go)
    :ok
  end

  # (the answer to the closed alias makes the link again)
  def ask(bob) do
    pid = receive(do: ({:ready, pid} -> pid))

    r =
      try do
        :sys.get_state(pid, 50)
      catch
        :exit, {:timeout, _} -> :timeout
      end

    Fix.RemoteStop.Arrived.wait(bob)
    true = Node.disconnect(node(bob))
    await_link()
    {r, Node.list() != []}
  end

  # (the model's nodes have these names, real nodes do not)
  defp model?, do: node() in [:left, :right]

  # For the link that a late answer makes again: 300 ms on the model's
  # clock, which are over when nothing else can happen. Real nodes are
  # looked at until it is there, for two seconds at most.
  defp await_link(looks \\ 200) do
    cond do
      model?() -> Process.sleep(300)
      Node.list() != [] or looks == 0 -> :ok
      true -> Process.sleep(10) && await_link(looks - 1)
    end
  end
end
