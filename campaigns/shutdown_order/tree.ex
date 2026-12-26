defmodule Campaign.ShutdownOrder do
  def start_store, do: Agent.start_link(fn -> [] end, name: :store)
  def start_tasks, do: Task.Supervisor.start_link(name: :tasks)

  # The worker has accepted a job. During shutdown it records that job in
  # a sibling Agent and waits for acknowledgement.
  def run(mode) do
    Process.flag(:trap_exit, true)
    store = %{id: :store, start: {__MODULE__, :start_store, []}}

    tasks = %{
      id: :tasks,
      start: {__MODULE__, :start_tasks, []},
      type: :supervisor
    }

    children = if mode == :reversed, do: [tasks, store], else: [store, tasks]
    {:ok, tree} = Supervisor.start_link(children, strategy: :one_for_one)
    parent = self()
    store_pid = Process.whereis(:store)
    supervisor = Process.whereis(:tasks)
    shutdown = if mode == :kill, do: :brutal_kill, else: 5000

    {:ok, task} =
      Task.Supervisor.start_child(supervisor, fn -> finish(parent, store_pid) end,
        shutdown: shutdown
      )

    receive do: (:accepted -> :ok)
    :ok = Supervisor.stop(tree, :shutdown)
    receive do: ({:EXIT, ^tree, :shutdown} -> :ok)
    false = Process.alive?(task)
    false = Process.alive?(supervisor)
    false = Process.alive?(store_pid)

    receive do
      {:finished, reply} -> reply
    after
      0 -> :no_cleanup
    end
  end

  defp finish(parent, store) do
    Process.flag(:trap_exit, true)
    send(parent, :accepted)

    receive do
      {:EXIT, _, :shutdown} ->
        result =
          try do
            :ok = Agent.update(store, &[:job | &1])
            Agent.get(store, & &1)
          catch
            :exit, {:noproc, _} -> :no_store
          end

        send(parent, {:finished, result})
    end
  end

  def saved(view), do: view.result.c1 == {:ok, [:job]}
  def outcome(view, value), do: view.result.c1 == {:ok, value}
end
