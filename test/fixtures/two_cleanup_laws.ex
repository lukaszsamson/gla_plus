defmodule Fix.TwoCleanupLaws do
  # Programs on which Laws.cleanup_on_return/2 and Laws.resources_released/2
  # do not agree. The whole client function is the operation.
  alias GlaPlus.Operation

  def idle, do: Operation.run(:whole, fn -> :done end)

  # (a client that starts a process which stays)
  def starts do
    spawn(fn -> receive do: (:never -> :ok) end)
    :started
  end

  # A process that the client starts starts one that stays, and ends.
  def grandchild do
    Operation.run(:whole, fn ->
      {_, ref} = spawn_monitor(fn -> spawn(fn -> receive do: (:never -> :ok) end) end)
      receive do: ({:DOWN, ^ref, _, _, _} -> :done)
    end)
  end

  def exits, do: Operation.run(:whole, fn -> exit(:boom) end)

  # A timer whose message is for a name that nobody has.
  def free_name(back?) do
    Operation.run(:whole, fn ->
      timer = Process.send_after(:fix207_nobody, :hello, 5000)
      if back?, do: timer, else: :done
    end)
  end
end
