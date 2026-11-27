# DynamicSupervisor: Elixir's own module, as a GenServer started during
# the run.
defmodule Fix.DynSup.Worker do
  use GenServer, restart: :transient

  def start_link(n), do: GenServer.start_link(__MODULE__, n)
  def init(:refuse), do: :ignore
  def init(:fail), do: {:stop, :failed}
  def init(n), do: {:ok, n}
  def handle_call(:get, _from, n), do: {:reply, n, n}
  def handle_call(:inc, _from, n), do: {:reply, n + 1, n + 1}
  def handle_cast(:crash, _n), do: exit(:crashed)
  def handle_cast(:stop, n), do: {:stop, :normal, n}
end

defmodule Fix.DynSup do
  alias Fix.DynSup.Worker

  def start do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
    {:ok, w} = DynamicSupervisor.start_child(sup, {Worker, 5})
    {GenServer.call(w, :inc), DynamicSupervisor.count_children(sup)}
  end

  def two do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
    {:ok, a} = DynamicSupervisor.start_child(sup, {Worker, 1})
    {:ok, b} = DynamicSupervisor.start_child(sup, {Worker, 2})
    kids = DynamicSupervisor.which_children(sup)
    {GenServer.call(a, :get), GenServer.call(b, :get), length(kids), a != b}
  end

  # init/1 of the child says no
  def refused do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
    a = DynamicSupervisor.start_child(sup, {Worker, :refuse})
    b = DynamicSupervisor.start_child(sup, {Worker, :fail})
    {a, b, DynamicSupervisor.count_children(sup).active}
  end

  def max_children do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one, max_children: 1)
    {:ok, _} = DynamicSupervisor.start_child(sup, {Worker, 1})
    DynamicSupervisor.start_child(sup, {Worker, 2})
  end

  def terminate do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
    {:ok, w} = DynamicSupervisor.start_child(sup, {Worker, 5})
    ref = Process.monitor(w)
    r = DynamicSupervisor.terminate_child(sup, w)

    receive do
      {:DOWN, ^ref, _, _, reason} ->
        {r, reason, DynamicSupervisor.terminate_child(sup, w),
         DynamicSupervisor.count_children(sup).active}
    end
  end

  # a transient child that crashes is started again, with another pid
  def restart do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
    {:ok, w} = DynamicSupervisor.start_child(sup, {Worker, 5})
    ref = Process.monitor(w)
    GenServer.cast(w, :crash)

    receive do
      {:DOWN, ^ref, _, _, reason} ->
        # the call is served after the supervisor has handled the exit
        [{:undefined, pid, :worker, [Worker]}] = DynamicSupervisor.which_children(sup)
        {reason, pid != w, GenServer.call(pid, :get)}
    end
  end

  # a transient child that stops normally is not started again
  def normal do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
    {:ok, w} = DynamicSupervisor.start_child(sup, {Worker, 5})
    ref = Process.monitor(w)
    GenServer.cast(w, :stop)

    receive do
      {:DOWN, ^ref, _, _, reason} -> {reason, DynamicSupervisor.which_children(sup)}
    end
  end

  def gives_up do
    Process.flag(:trap_exit, true)
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one, max_restarts: 0)
    {:ok, w} = DynamicSupervisor.start_child(sup, {Worker, 5})
    ref = Process.monitor(w)
    GenServer.cast(w, :crash)

    receive do
      {:EXIT, ^sup, reason} ->
        receive do
          {:DOWN, ^ref, _, _, why} -> {reason, why}
        end
    end
  end

  def stop do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
    {:ok, w} = DynamicSupervisor.start_child(sup, {Worker, 5})
    ref = Process.monitor(w)
    :ok = DynamicSupervisor.stop(sup)

    receive do
      {:DOWN, ^ref, _, _, reason} -> {reason, Process.alive?(sup)}
    end
  end

  # under a supervisor, by name
  def under do
    children = [{DynamicSupervisor, name: :dyn, strategy: :one_for_one}]
    {:ok, _} = Supervisor.start_link(children, strategy: :one_for_one)
    {:ok, w} = DynamicSupervisor.start_child(:dyn, {Worker, 7})
    GenServer.call(w, :get)
  end
end
