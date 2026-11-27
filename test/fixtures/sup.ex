# Supervisors: OTP's supervisor.erl as the callback module of a GenServer
# started during the run.
defmodule Fix.Sup.Worker do
  use GenServer

  def start_link(arg), do: GenServer.start_link(__MODULE__, arg, name: :worker)
  def init(n), do: {:ok, n}
  def handle_call(:get, _from, n), do: {:reply, n, n}
  def handle_call(:inc, _from, n), do: {:reply, n + 1, n + 1}
  def handle_cast(:crash, _n), do: exit(:crashed)
end

defmodule Fix.Sup.Spec do
  @behaviour :supervisor
  def init(arg) do
    {:ok,
     {%{strategy: :one_for_one, intensity: 1, period: 5},
      [%{id: :w, start: {Fix.Sup.Worker, :start_link, [arg]}}]}}
  end
end

defmodule Fix.Sup.Strict do
  @behaviour :supervisor
  def init(arg) do
    {:ok,
     {%{strategy: :one_for_one, intensity: 0, period: 5},
      [%{id: :w, start: {Fix.Sup.Worker, :start_link, [arg]}}]}}
  end
end

defmodule Fix.Sup do
  def erl do
    {:ok, sup} = :supervisor.start_link(Fix.Sup.Spec, 5)
    v = GenServer.call(:worker, :inc)
    {is_pid(sup), v}
  end

  # the worker crashes: the supervisor starts it again, with the first state
  def restart do
    {:ok, _sup} = :supervisor.start_link(Fix.Sup.Spec, 5)
    6 = GenServer.call(:worker, :inc)
    pid = Process.whereis(:worker)
    ref = Process.monitor(pid)
    GenServer.cast(:worker, :crash)

    receive do
      {:DOWN, ^ref, _, _, reason} -> {reason, call_again()}
    end
  end

  defp call_again do
    try do
      GenServer.call(:worker, :get)
    catch
      :exit, {:noproc, _} -> :noproc
    end
  end

  def elixir do
    {:ok, sup} = Supervisor.start_link([{Fix.Sup.Worker, 5}], strategy: :one_for_one)
    {is_pid(sup), GenServer.call(:worker, :inc)}
  end

  # more crashes than the supervisor allows (here: none): it gives up, and
  # who started it (linked, trapping exits) sees that
  def gives_up do
    Process.flag(:trap_exit, true)
    {:ok, sup} = :supervisor.start_link(Fix.Sup.Strict, 5)
    GenServer.cast(:worker, :crash)

    receive do
      {:EXIT, ^sup, reason} -> {:supervisor_down, reason, Process.whereis(:worker)}
    end
  end

  # the supervisor is told to shut down: its child goes first
  def shutdown do
    Process.flag(:trap_exit, true)
    {:ok, sup} = Supervisor.start_link([{Fix.Sup.Worker, 5}], strategy: :one_for_one)
    ref = Process.monitor(Process.whereis(:worker))
    Process.exit(sup, :shutdown)

    receive do
      {:EXIT, ^sup, reason} ->
        receive do
          {:DOWN, ^ref, _, _, why} -> {reason, why}
        after
          0 -> {reason, :worker_still_there}
        end
    end
  end

  def children do
    {:ok, sup} = Supervisor.start_link([{Fix.Sup.Worker, 5}], strategy: :one_for_one)
    [{id, pid, type, mods}] = Supervisor.which_children(sup)
    {id, pid == Process.whereis(:worker), type, mods, Supervisor.count_children(sup)}
  end

  # one_for_all: one child crashes, the other is restarted too
  def all do
    children = [
      Supervisor.child_spec({Fix.Sup.Named, :one}, id: :one),
      Supervisor.child_spec({Fix.Sup.Named, :two}, id: :two)
    ]

    {:ok, _sup} = Supervisor.start_link(children, strategy: :one_for_all)
    1 = GenServer.call(:two, :inc)
    r1 = Process.monitor(Process.whereis(:one))
    r2 = Process.monitor(Process.whereis(:two))
    GenServer.cast(:one, :crash)

    receive do
      {:DOWN, ^r1, _, _, a} ->
        receive do
          {:DOWN, ^r2, _, _, b} -> {a, b}
        end
    end
  end
end

defmodule Fix.Sup.Named do
  use GenServer
  def start_link(name), do: GenServer.start_link(__MODULE__, 0, name: name)
  def init(n), do: {:ok, n}
  def handle_call(:inc, _from, n), do: {:reply, n + 1, n + 1}
  def handle_cast(:crash, _n), do: exit(:crashed)
end
