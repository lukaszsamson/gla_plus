# A server that starts processes and keeps a record of them, as a supervisor does,
# and ways to get the record wrong (test/step212_orphans_test.exs).
defmodule Fix.Orphans212.Worker do
  use GenServer

  # (a second one with a name that is taken is not started, and says :ignore)
  def start_link(name) do
    case GenServer.start_link(__MODULE__, name, name: name) do
      {:error, {:already_started, _}} -> :ignore
      other -> other
    end
  end

  def init(name), do: {:ok, name}
  def handle_cast(:stop, name), do: {:stop, :normal, name}
end

defmodule Fix.Orphans212 do
  use GenServer
  alias Fix.Orphans212.Worker

  # `how`: :right, or what is wrong:
  #   :forgets  a child is taken over: its record goes before the start, and when
  #             the start says :ignore, since the child still runs, none is written
  #   :keeps    the exit of a child is read, and its record stays
  #   :table    :right, with the records in an ETS table
  def start_link(how, name), do: GenServer.start_link(__MODULE__, how, name: name)

  def init(how) do
    Process.flag(:trap_exit, true)
    table = if how == :table, do: :ets.new(:children, [:set, :protected])
    {:ok, %{how: how, children: %{}, table: table}}
  end

  def handle_call({:start, name}, _from, s) do
    case Worker.start_link(name) do
      {:ok, pid} -> {:reply, {:ok, pid}, record(s, name, pid)}
      :ignore -> {:reply, :ignore, s}
    end
  end

  def handle_call({:take_over, name}, _from, s) do
    without = %{s | children: Map.delete(s.children, name)}

    case Worker.start_link(name) do
      {:ok, pid} -> {:reply, {:ok, pid}, record(without, name, pid)}
      :ignore when s.how == :forgets -> {:reply, :ignore, without}
      :ignore -> {:reply, :ignore, s}
    end
  end

  def handle_call(:list, _from, s), do: {:reply, Map.values(s.children), s}

  def handle_info({:EXIT, _pid, _reason}, %{how: :keeps} = s), do: {:noreply, s}

  def handle_info({:EXIT, pid, _reason}, s) do
    if s.table, do: :ets.match_delete(s.table, {:_, pid})
    {:noreply, %{s | children: for({k, p} <- s.children, p != pid, into: %{}, do: {k, p})}}
  end

  defp record(%{table: nil} = s, name, pid), do: put_in(s.children[name], pid)

  defp record(s, name, pid) do
    :ets.insert(s.table, {name, pid})
    s
  end

  # ---- clients
  def take(owner, name) do
    {:ok, _} = GenServer.call(owner, {:start, name})
    GenServer.call(owner, {:take_over, name})
  end

  def lose(owner, name) do
    {:ok, pid} = GenServer.call(owner, {:start, name})
    GenServer.cast(pid, :stop)
  end

  # an owner that is started during the run and has its records in a table
  def with_table do
    {:ok, _} = start_link(:table, :owner212)
    lose(:owner212, :a212)
    {:ok, _} = GenServer.call(:owner212, {:start, :b212})
    :done
  end

  def nothing, do: :ok

  # a process that is no owner's
  def stray(owner) do
    {:ok, _} = GenServer.call(owner, {:start, :a212})
    spawn(__MODULE__, :wait, [])
  end

  def wait, do: receive(do: (:stop -> :ok))

  # ---- OTP's supervisors
  def child(name, restart \\ :permanent),
    do: %{id: name, start: {Worker, :start_link, [name]}, restart: restart}

  # a DynamicSupervisor under a Supervisor: one child that ends and is started
  # again, one that is stopped, one that ends for good
  def tree do
    {:ok, _} =
      Supervisor.start_link(
        [child(:a212), {DynamicSupervisor, name: :dyn212, strategy: :one_for_one}],
        strategy: :one_for_one,
        name: :sup212
      )

    {:ok, _} = DynamicSupervisor.start_child(:dyn212, child(:b212))
    GenServer.cast(:b212, :stop)
    :done
  end

  def dynamic do
    {:ok, _} = DynamicSupervisor.start_link(name: :dyn212, strategy: :one_for_one)
    {:ok, pid} = DynamicSupervisor.start_child(:dyn212, child(:a212))
    {:ok, _} = DynamicSupervisor.start_child(:dyn212, child(:b212, :temporary))
    GenServer.cast(:b212, :stop)
    :ok = DynamicSupervisor.terminate_child(:dyn212, pid)
    {:ok, _} = DynamicSupervisor.start_child(:dyn212, child(:c212))
    :done
  end

  def single do
    {:ok, _} = DynamicSupervisor.start_link(name: :dyn212, strategy: :one_for_one)
    {:ok, _} = DynamicSupervisor.start_child(:dyn212, child(:a212, :temporary))
    :done
  end

  # (for a stub of DynamicSupervisor.delete_child/2: the record of a child that
  # ended stays)
  def not_deleted(_pid, state), do: state

  def simple do
    spec = %{id: :any, start: {Worker, :start_link, []}, restart: :temporary}
    {:ok, _} = :supervisor.start_link({:local, :simple212}, __MODULE__.Simple, spec)
    {:ok, _} = :supervisor.start_child(:simple212, [:a212])
    {:ok, _} = :supervisor.start_child(:simple212, [:b212])
    GenServer.cast(:a212, :stop)
    :done
  end

  # ---- for the law
  def children(view, owner), do: Map.values((view.state[owner] || %{children: %{}}).children)

  def in_table(view, owner) do
    with %{^owner => pid} <- view.registered,
         %{^pid => %{table: table}} <- view.states do
      for {_name, pid} <- view.tables[table], do: pid
    else
      _ -> []
    end
  end

  def strays(view), do: for({pid, _} <- view.started, not is_map_key(view.states, pid), do: pid)
  def no_list(_view, _owner), do: :none
  def no_pids(_view, _owner), do: [:nobody]
end

defmodule Fix.Orphans212.Simple do
  def init(spec), do: {:ok, {%{strategy: :simple_one_for_one}, [spec]}}
end
