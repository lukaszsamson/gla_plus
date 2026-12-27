# elixir enter_call_raises.exs [RUNS]
#
# A callback goes from :a to :b with new data, and the state enter call of :b
# ends the machine. With {:stop, reason} or a bad return terminate/3 gets the
# new state and data; with an exception it gets the old ones: the state :a,
# which the machine had left, and data without what the callback had put in.
defmodule Enter do
  @behaviour :gen_statem
  def callback_mode, do: [:handle_event_function, :state_enter]
  def init({owner, how}), do: {:ok, :a, {owner, how, :old_data}}
  def handle_event(:enter, _, :a, _), do: :keep_state_and_data
  def handle_event(:enter, :a, :b, {_, how, :new_data}), do: finish(how)
  def handle_event(:cast, :go, :a, {o, how, _}), do: {:next_state, :b, {o, how, :new_data}}

  defp finish(:stop), do: {:stop, :shutdown}
  defp finish(:bad_return), do: :nonsense
  defp finish(:raise), do: raise("no")
  defp finish(:exit), do: exit(:shutdown)
  def terminate(_, state, {owner, _, data}), do: send(owner, {:terminate, state, data})
end

Logger.configure(level: :none)
Process.flag(:trap_exit, true)
runs = String.to_integer(List.first(System.argv()) || "200")
IO.puts("OTP #{System.otp_release()}, #{runs} runs a row: what terminate/3 is given")

for how <- [:stop, :bad_return, :raise, :exit] do
  got =
    for _ <- 1..runs do
      {:ok, pid} = :gen_statem.start_link(Enter, {self(), how}, [])
      :gen_statem.cast(pid, :go)
      receive(do: ({:terminate, state, data} -> {state, data}))
    end

  IO.puts("the enter call ends with #{how}: #{inspect(Enum.frequencies(got))}")
end
