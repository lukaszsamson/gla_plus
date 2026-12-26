defmodule Fix.RemoteStopAndReply do
  @behaviour :gen_statem

  def callback_mode, do: :handle_event_function
  def init(_), do: {:ok, :up, nil}

  # No terminate/3: the reply and the end of the machine are one step.
  def handle_event({:call, from}, :stop, _, _),
    do: {:stop_and_reply, :normal, [{:reply, from, :bye}]}

  def ask(_other) do
    receive do
      {:server, pid} -> :gen_statem.call(pid, :stop)
    end
  catch
    :exit, {reason, _} -> {:exit, reason}
  end

  def serve(other) do
    {:ok, pid} = :gen_statem.start(__MODULE__, nil, [])
    ref = Process.monitor(pid)
    send(other, {:server, pid})

    receive do
      {:DOWN, ^ref, :process, ^pid, reason} -> reason
    end
  end
end
