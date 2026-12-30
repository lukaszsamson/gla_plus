# For real nodes only (test/real_runs_test.exs).
defmodule Fix.BlocksNode do
  # The process that answers the calls of `:peer` stands still, and the
  # node with it as far as the harness can see.
  def blocks(_other) do
    Process.sleep(300)
    :erlang.suspend_process(Process.whereis(:user))
    # (such a node does not hear that it is to stop, and would stay: it ends
    # by itself, later than the 5 seconds that the harness waits for a call)
    Process.sleep(12_000)
    :erlang.halt(0, flush: false)
  end

  def done(_other), do: :done
end
