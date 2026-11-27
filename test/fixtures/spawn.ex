# Processes started during the run.
defmodule Fix.Spawn do
  # a process started with a closure sends to the one that started it
  def closure do
    me = self()
    pid = spawn(fn -> send(me, {:hi, self()}) end)

    receive do
      {:hi, ^pid} -> :got
    end
  end

  # ... with a module, a function and arguments
  def mfa do
    spawn(__MODULE__, :echo, [self(), :mfa])

    receive do
      m -> m
    end
  end

  def echo(to, v), do: send(to, {:echo, v})

  def proclib do
    :proc_lib.spawn_link(__MODULE__, :echo, [self(), :proc_lib])

    receive do
      m -> m
    end
  end

  # a linked process that fails takes the one that started it with it ...
  def linked_crash do
    spawn_link(fn -> exit(:boom) end)

    receive do
      :never -> :ok
    end
  end

  # ... unless that one traps exits
  def linked_trap do
    Process.flag(:trap_exit, true)
    pid = spawn_link(fn -> exit(:boom) end)

    receive do
      {:EXIT, ^pid, reason} -> {:exit, reason}
    end
  end

  def monitored do
    {pid, ref} = spawn_monitor(fn -> :ok end)

    receive do
      {:DOWN, ^ref, :process, ^pid, reason} -> {:down, reason}
    end
  end

  # an error nobody catches: the reason has a stacktrace on the BEAM
  def monitored_error do
    {pid, ref} = spawn_monitor(fn -> :erlang.error(:bad) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {reason, _stack}} -> {:down, reason}
      {:DOWN, ^ref, :process, ^pid, reason} -> {:down, reason}
    end
  end

  # two started processes: their messages arrive in either order
  def race do
    me = self()
    spawn(fn -> send(me, :a) end)
    spawn(fn -> send(me, :b) end)

    x =
      receive do
        m -> m
      end

    y =
      receive do
        m -> m
      end

    [x, y]
  end

  # a started process calls a server
  def worker_calls(server) do
    me = self()
    spawn(fn -> send(me, {:value, GenServer.call(server, :get)}) end)

    receive do
      {:value, v} -> v
    end
  end

  # a started process starts one itself
  def nested do
    me = self()
    spawn(fn -> spawn(fn -> send(me, :deep) end) end)

    receive do
      m -> m
    end
  end

  # the process that started a linked one dies: the linked one goes too
  def orphan do
    me = self()

    {mid, ref} =
      spawn_monitor(fn ->
        kid =
          spawn_link(fn ->
            receive do
              :never -> :ok
            end
          end)

        send(me, {:kid, kid})
        exit(:gone)
      end)

    kid =
      receive do
        {:kid, kid} -> kid
      end

    kref = Process.monitor(kid)

    receive do
      {:DOWN, ^ref, :process, ^mid, :gone} -> :ok
    end

    receive do
      {:DOWN, ^kref, :process, ^kid, reason} -> {:kid_down, reason}
    end
  end

  # a worker per item, the answers collected in the order of the items
  def pmap(items) do
    me = self()

    items
    |> Enum.map(fn x ->
      spawn_link(fn -> send(me, {self(), x * 2}) end)
    end)
    |> Enum.map(fn pid ->
      receive do
        {^pid, v} -> v
      end
    end)
  end

  def many(0), do: :ok

  def many(n) do
    spawn(fn -> :ok end)
    many(n - 1)
  end
end

defmodule Fix.Spawn.Srv do
  use GenServer
  def init(v), do: {:ok, v}
  def handle_call(:get, _from, v), do: {:reply, v, v}

  # a server that hands work to a process it starts, and answers later
  def handle_call({:work, x}, from, v) do
    spawn_link(fn -> GenServer.reply(from, x + v) end)
    {:noreply, v}
  end

  def work(server, x), do: GenServer.call(server, {:work, x})
  def get(server), do: GenServer.call(server, :get)
end
