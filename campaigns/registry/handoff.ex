defmodule Campaign.Handoff do
  alias Campaign.Index

  def run, do: run(fn _ -> Process.sleep(1) end)

  def run(wait) do
    {:ok, _} = Registry.start_link(keys: :unique, name: Index, partitions: 1)
    parent = self()

    holder =
      spawn(fn ->
        Registry.lock(Index, :key, fn ->
          send(parent, :held)
          receive do: (:unexpected -> exit(:released))
        end)
      end)

    receive do: (:held -> :ok)

    first =
      spawn(fn ->
        Registry.lock(Index, :key, fn -> exit(:entered_early) end)
      end)

    wait.([first])

    second =
      spawn(fn ->
        Registry.lock(Index, :key, fn ->
          false = Process.alive?(holder)
          send(parent, :acquired)
        end)

        send(parent, :returned)
      end)

    wait.([first, second])
    kill(first)
    kill(holder)
    receive do: (:acquired -> :ok)
    receive do: (:returned -> :ok)
    Registry.lock(Index, :key, fn -> :reused end)
  end

  defp kill(pid) do
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    receive do: ({:DOWN, ^ref, :process, ^pid, :killed} -> :ok)
  end

  def recovered(view), do: view.result.c1 == {:ok, :reused}
end
