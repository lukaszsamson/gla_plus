defmodule Fix.ErpcAbandon do
  def idle(_), do: :ok

  def run(peer), do: abandoned(peer, false)
  def killed(peer), do: abandoned(peer, true)

  defp abandoned(peer, kill) do
    caller = self()

    result =
      try do
        :erpc.call(
          node(peer),
          fn ->
            send(caller, {:worker, self()})

            receive do
              :release -> :done
            end
          end,
          0
        )
      catch
        :error, {:erpc, :timeout} -> :abandoned
      end

    pid =
      receive do
        {:worker, pid} -> pid
      end

    ref = Process.monitor(pid)
    if kill, do: Process.exit(pid, :kill), else: send(pid, :release)

    receive do
      {:DOWN, ^ref, :process, ^pid, {_, :return, :done}} -> {result, :returned}
      {:DOWN, ^ref, :process, ^pid, reason} -> {result, reason}
    end
  end
end
