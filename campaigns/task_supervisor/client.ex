defmodule Campaign.SupervisedTasks do
  def run(mode) do
    {:ok, supervisor} = Task.Supervisor.start_link()
    parent = self()

    case mode do
      m when m in [:linked, :independent] ->
        {caller, ref} =
          spawn_monitor(fn ->
            job = fn -> wait(parent) end

            task =
              case m do
                :linked -> Task.Supervisor.async(supervisor, job)
                :independent -> Task.Supervisor.async_nolink(supervisor, job)
              end

            send(parent, {:started, task.pid})
            receive do: (:never -> :ok)
          end)

        worker = receive do: ({:started, pid} -> pid)
        receive do: ({:ready, ^worker} -> :ok)
        mon = Process.monitor(worker)
        Process.exit(caller, :kill)
        receive do: ({:DOWN, ^ref, :process, ^caller, :killed} -> :ok)

        if m == :linked do
          receive do: ({:DOWN, ^mon, :process, ^worker, :killed} -> :ok)
        else
          send(worker, :finish)
          receive do: ({:finished, ^worker} -> :ok)
          receive do: ({:DOWN, ^mon, :process, ^worker, :normal} -> :ok)
        end

        Supervisor.stop(supervisor)

      m when m in [:cancel, :race, :returned] ->
        task =
          Task.Supervisor.async_nolink(supervisor, fn ->
            send(parent, {:ready, self()})
            receive do: (:finish -> :done)
          end)

        worker = task.pid
        receive do: ({:ready, ^worker} -> :ok)

        case m do
          :cancel ->
            :ok

          :race ->
            send(worker, :finish)

          :returned ->
            mon = Process.monitor(worker)
            send(worker, :finish)
            receive do: ({:DOWN, ^mon, :process, ^worker, :normal} -> :ok)
        end

        result = Task.shutdown(task, :brutal_kill)
        false = Process.alive?(worker)
        :ok = Supervisor.stop(supervisor)
        result

      m when m in [:shutdown, :brutal] ->
        shutdown = if m == :shutdown, do: :infinity, else: :brutal_kill

        {:ok, worker} =
          Task.Supervisor.start_child(
            supervisor,
            fn ->
              Process.flag(:trap_exit, true)
              send(parent, {:ready, self()})
              receive do: ({:EXIT, ^supervisor, :shutdown} -> send(parent, :cleaned))
            end,
            shutdown: shutdown
          )

        receive do: ({:ready, ^worker} -> :ok)
        :ok = Supervisor.stop(supervisor)
        false = Process.alive?(worker)

        receive do
          :cleaned -> :ok
        after
          0 -> :skipped
        end
    end
  end

  defp wait(parent) do
    send(parent, {:ready, self()})
    receive do: (:finish -> send(parent, {:finished, self()}))
    :done
  end
end
