# Two actions that a state enter call may not return, and the reason the
# machine ends with (terminate/3 is given it).
defmodule GS.EnterReason do
  @behaviour :gen_statem
  def callback_mode, do: [:handle_event_function, :state_enter]
  def init(arg), do: {:ok, :a, arg}
  def handle_event(:enter, _, :a, {_, action}), do: {:keep_state_and_data, [action]}
  def terminate({reason, _}, _, {owner, _}), do: send(owner, {:reason, reason})

  def postpone, do: run({:postpone, true})
  def next_event, do: run({:next_event, :nonsense, 1})

  defp run(action) do
    Process.flag(:trap_exit, true)
    {:ok, _} = :gen_statem.start_link(__MODULE__, {self(), action}, [])
    receive(do: ({:reason, reason} -> reason))
  end

  def ends(view), do: view.result.c1
end
