# A start option that OTP does not know: gen ignores it. Horde passes the whole of its
# child options on (processes_supervisor.ex: start_link/1), with :shutdown and :type.
defmodule HC.StartOption do
  use GenServer
  def init(arg), do: {:ok, arg}

  def run do
    {:ok, pid} = GenServer.start_link(__MODULE__, 1, shutdown: :infinity)
    is_pid(pid)
  end
end
