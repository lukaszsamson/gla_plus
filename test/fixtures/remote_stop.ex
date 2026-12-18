defmodule Fix.RemoteStop.Server do
  use GenServer

  def init(owner), do: {:ok, owner}

  def handle_info(:work, :slow) do
    Process.sleep(80)
    {:noreply, :slow}
  end

  def handle_info(:block, owner) do
    send(owner, :blocked)
    receive do: (:go -> {:noreply, owner})
  end

  def terminate(:shutdown, :slow), do: Process.sleep(80)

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

  def apart(bob) do
    true = Node.disconnect(node(bob))
    GenServer.stop(bob)
  catch
    :exit, {{{:nodedown, _}, {:sys, :terminate, _}}, {GenServer, :stop, _}} -> :down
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
    GenServer.stop(worker, :shutdown, 120)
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
