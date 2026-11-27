# GenServers started during the run.
defmodule Fix.Start.Counter do
  use GenServer

  def init({:stop, reason}), do: {:stop, reason}
  def init(:ignore), do: :ignore
  def init(:raise), do: :erlang.error(:bad_init)
  def init({:later, n}), do: {:ok, 0, {:continue, {:set, n}}}

  def init({:tell, pid, n}) do
    send(pid, {:init, self()})
    {:ok, n}
  end

  def init(n), do: {:ok, n}

  def handle_continue({:set, n}, _), do: {:noreply, n}

  def handle_call(:get, _from, n), do: {:reply, n, n}
  def handle_call(:inc, _from, n), do: {:reply, n + 1, n + 1}
  def handle_call(:stop, _from, n), do: {:stop, :normal, :bye, n}
  def handle_cast(:crash, _n), do: exit(:crashed)
end

# A server that starts a worker per key and remembers it.
defmodule Fix.Start.Pool do
  use GenServer
  alias Fix.Start.Counter

  def init(_), do: {:ok, %{}}

  def handle_call({:worker, key}, _from, workers) do
    case workers do
      %{^key => pid} ->
        {:reply, pid, workers}

      _ ->
        {:ok, pid} = GenServer.start_link(Counter, 0)
        {:reply, pid, Map.put(workers, key, pid)}
    end
  end

  def handle_call(:count, _from, workers), do: {:reply, map_size(workers), workers}

  def bump(pool, key) do
    pid = GenServer.call(pool, {:worker, key})
    GenServer.call(pid, :inc)
  end
end

# A server with terminate/2 that reports to whoever started it.
defmodule Fix.Start.Reporter do
  use GenServer
  def init(to), do: {:ok, to}
  def handle_call(:stop, _from, to), do: {:stop, :normal, :ok, to}

  def terminate(reason, to) do
    send(to, {:terminated, reason})
    :ok
  end
end

defmodule Fix.Start.SelfAware do
  use GenServer
  def init(_), do: {:ok, Process.whereis(:aware) == self()}
  def handle_call(:seen, _from, s), do: {:reply, s, s}
end

defmodule Fix.Start do
  alias Fix.Start.{Counter, Reporter}

  def use_it do
    {:ok, pid} = GenServer.start_link(Counter, 5)
    a = GenServer.call(pid, :inc)
    b = GenServer.call(pid, :get)
    {a, b}
  end

  def unlinked do
    {:ok, pid} = GenServer.start(Counter, 1)
    GenServer.call(pid, :get)
  end

  def erlang_style do
    {:ok, pid} = :gen_server.start_link(Counter, 2, [])
    :gen_server.call(pid, :get)
  end

  # init/1 answers before start_link returns
  def init_first do
    {:ok, pid} = GenServer.start_link(Counter, {:tell, self(), 3})

    receive do
      {:init, ^pid} -> GenServer.call(pid, :get)
    after
      0 -> :init_not_done
    end
  end

  def continued do
    {:ok, pid} = GenServer.start_link(Counter, {:later, 9})
    GenServer.call(pid, :get)
  end

  def stops(reason) do
    Process.flag(:trap_exit, true)
    r = GenServer.start_link(Counter, {:stop, reason})

    receive do
      {:EXIT, _pid, why} -> {r, {:exit, why}}
    after
      0 -> {r, :no_exit}
    end
  end

  def ignored_linked do
    Process.flag(:trap_exit, true)
    r = GenServer.start_link(Counter, :ignore)

    receive do
      {:EXIT, _pid, why} -> {r, {:exit, why}}
    after
      0 -> {r, :no_exit}
    end
  end

  def via, do: GenServer.start_link(Counter, 1, name: {:via, Registry, {:reg, :k}})

  # a name: calls by name, a second start under it, the name after the end
  def named do
    {:ok, pid} = GenServer.start_link(Counter, 1, name: :counter)
    again = GenServer.start_link(Counter, 2, name: :counter)
    v = GenServer.call(:counter, :inc)
    same = Process.whereis(:counter) == pid and GenServer.whereis(:counter) == pid
    ref = Process.monitor(pid)
    :bye = GenServer.call(:counter, :stop)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end

    {:ok, pid2} = GenServer.start_link(Counter, 7, name: :counter)

    {again == {:error, {:already_started, pid}}, v, same, Process.whereis(:counter) == pid2,
     GenServer.call(:counter, :get)}
  end

  def erlang_named do
    {:ok, pid} = :gen_server.start_link({:local, :ecounter}, Counter, 4, [])
    {:erlang.whereis(:ecounter) == pid, :gen_server.call(:ecounter, :get)}
  end

  # the name is there while init/1 runs
  def named_in_init do
    {:ok, pid} = GenServer.start_link(Fix.Start.SelfAware, nil, name: :aware)
    GenServer.call(pid, :seen)
  end

  def registers do
    me = self()

    pid =
      spawn_link(fn ->
        receive do
          {:ping, from} -> send(from, :pong)
        end

        # (it stays until it is told to go: its name is still taken)
        receive do
          :stop -> :ok
        end
      end)

    true = Process.register(pid, :worker)

    twice =
      try do
        Process.register(pid, :other)
      rescue
        ArgumentError -> :badarg
      end

    taken =
      try do
        Process.register(me, :worker)
      rescue
        ArgumentError -> :badarg
      end

    send(:worker, {:ping, me})

    receive do
      :pong -> :ok
    end

    true = Process.unregister(:worker)
    send(pid, :stop)

    gone =
      try do
        send(:worker, :x)
      rescue
        ArgumentError -> :badarg
      end

    {twice, taken, Process.whereis(:worker), gone}
  end

  def stops_start(reason), do: GenServer.start(Counter, {:stop, reason})
  def ignored, do: GenServer.start(Counter, :ignore)

  # without trap_exit the failed start takes the caller with it
  def stops_untrapped do
    GenServer.start_link(Counter, {:stop, :no})
  end

  def raises do
    case GenServer.start(Counter, :raise) do
      {:error, {reason, stack}} when is_list(stack) -> {:error, reason}
      other -> other
    end
  end

  # the started server stops: a monitor sees it
  def stop_it do
    {:ok, pid} = GenServer.start(Counter, 0)
    ref = Process.monitor(pid)
    :bye = GenServer.call(pid, :stop)

    receive do
      {:DOWN, ^ref, :process, ^pid, reason} -> {:down, reason}
    end
  end

  # the started server crashes: the linked starter gets the exit
  def crash_it do
    Process.flag(:trap_exit, true)
    {:ok, pid} = GenServer.start_link(Counter, 0)
    GenServer.cast(pid, :crash)

    receive do
      {:EXIT, ^pid, reason} -> {:exit, reason}
    end
  end

  def terminated do
    {:ok, pid} = GenServer.start_link(Reporter, self())
    :ok = GenServer.call(pid, :stop)

    receive do
      {:terminated, reason} -> {:terminated, reason}
    end
  end

  def two do
    {:ok, a} = GenServer.start_link(Counter, 1)
    {:ok, b} = GenServer.start_link(Counter, 10)
    GenServer.call(a, :inc)
    {GenServer.call(a, :get), GenServer.call(b, :get), a != b}
  end

  def count(pool), do: GenServer.call(pool, :count)
end
