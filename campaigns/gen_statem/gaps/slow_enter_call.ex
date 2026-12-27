# The callback asks for a timeout of 50 ms and changes the state; the state
# enter call takes 100 ms. gen_statem starts the timer after the enter call.
defmodule GS.SlowEnter do
  @behaviour :gen_statem
  def callback_mode, do: [:handle_event_function, :state_enter]
  def init(owner), do: {:ok, :a, owner}
  def handle_event(:enter, _, :a, _), do: :keep_state_and_data

  def handle_event(:enter, _, :b, _) do
    Process.sleep(100)
    :keep_state_and_data
  end

  def handle_event(:cast, :go, :a, d), do: {:next_state, :b, d, [{:state_timeout, 50, :timeout}]}

  def handle_event(_, content, :b, owner) do
    send(owner, {:b, content})
    :keep_state_and_data
  end

  # the timeout is due at 150 ms, the cast comes at 125
  def run do
    {:ok, pid} = :gen_statem.start_link(__MODULE__, self(), [])
    :gen_statem.cast(pid, :go)
    Process.sleep(125)
    :gen_statem.cast(pid, :cast)
    {next(), next()}
  end

  defp next, do: receive(do: ({:b, content} -> content))

  def ends(view), do: view.result.c1
end
