# Task: Elixir's own Task and Task.Supervised, from source.
defmodule Fix.Task.Srv do
  use GenServer
  def init(n), do: {:ok, n}
  def handle_call(:get, _from, n), do: {:reply, n, n}
  def handle_call({:add, k}, _from, n), do: {:reply, n + k, n + k}
  def handle_call({:set, v}, _from, _n), do: {:reply, :ok, v}
end

defmodule Fix.Task do
  def double(x), do: x * 2

  def async do
    t = Task.async(fn -> 21 * 2 end)
    Task.await(t)
  end

  def mfa do
    t = Task.async(__MODULE__, :double, [4])
    Task.await(t, :infinity)
  end

  # two tasks; their replies arrive in either order, each await takes its own
  def two do
    a = Task.async(fn -> :a end)
    b = Task.async(fn -> :b end)
    {Task.await(b, :infinity), Task.await(a, :infinity)}
  end

  def many do
    [1, 2]
    |> Enum.map(fn x -> Task.async(fn -> x * 10 end) end)
    |> Task.await_many(:infinity)
  end

  # the task fails: the caller is linked and goes down with it
  def crash do
    t = Task.async(fn -> exit(:boom) end)
    Task.await(t, :infinity)
  end

  # ... unless it traps exits: then await exits with the task's reason
  def crash_trapped do
    Process.flag(:trap_exit, true)
    t = Task.async(fn -> exit(:boom) end)

    try do
      Task.await(t, :infinity)
    catch
      :exit, {reason, {Task, :await, _}} -> {:caught, reason}
    end
  end

  def start do
    me = self()
    {:ok, pid} = Task.start(fn -> send(me, {:hello, self()}) end)

    receive do
      {:hello, ^pid} -> :ok
    end
  end

  def start_link do
    me = self()
    {:ok, pid} = Task.start_link(fn -> send(me, {:hello, self()}) end)

    receive do
      {:hello, ^pid} -> :ok
    end
  end

  def yield do
    t = Task.async(fn -> :done end)
    Task.yield(t, :infinity)
  end

  # the task never answers: shutdown ends it
  def shutdown do
    t = Task.async(fn -> receive(do: (:never -> :ok)) end)
    Task.shutdown(t, :brutal_kill)
  end

  # two tasks call one server
  def with_server(srv) do
    a = Task.async(fn -> GenServer.call(srv, {:add, 1}) end)
    b = Task.async(fn -> GenServer.call(srv, {:add, 2}) end)
    _ = Task.await(a, :infinity)
    _ = Task.await(b, :infinity)
    GenServer.call(srv, :get)
  end

  # read, then write: of two tasks that do it, one update can be lost
  def lost_update(srv) do
    bump = fn ->
      n = GenServer.call(srv, :get)
      GenServer.call(srv, {:set, n + 1})
    end

    a = Task.async(bump)
    b = Task.async(bump)
    _ = Task.await(a, :infinity)
    _ = Task.await(b, :infinity)
    GenServer.call(srv, :get)
  end

  def supervised do
    {:ok, sup} = Task.Supervisor.start_link()
    t = Task.Supervisor.async(sup, fn -> :from_supervised end)
    Task.await(t, :infinity)
  end

  def supervised_nolink do
    {:ok, sup} = Task.Supervisor.start_link()
    t = Task.Supervisor.async_nolink(sup, fn -> exit(:boom) end)

    receive do
      {:DOWN, ref, _, _, reason} when ref == t.ref -> {:down, reason}
    end
  end

  def supervised_child do
    me = self()
    {:ok, sup} = Task.Supervisor.start_link()
    {:ok, pid} = Task.Supervisor.start_child(sup, fn -> send(me, {:hi, self()}) end)

    receive do
      {:hi, ^pid} -> :ok
    end
  end
end
