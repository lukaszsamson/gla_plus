# elixir repeated_enter_call.exs [RUNS]
#
# "In this case OldState =:= State, which cannot happen for a subsequent state
# change, but will happen when repeating the state enter call." It does after
# an event. When the enter call itself returns repeat_state, the repeated one
# is given the state before the change again.
defmodule Repeat do
  @behaviour :gen_statem
  def callback_mode, do: [:handle_event_function, :state_enter]
  def init(owner), do: {:ok, :a, {owner, 0}}

  def handle_event(:enter, old, state, {owner, n}) do
    send(owner, {:enter, old, state})
    if state == :b and n < 2, do: {:repeat_state, {owner, n + 1}}, else: :keep_state_and_data
  end

  def handle_event(:cast, :go, :a, data), do: {:next_state, :b, data}
  def handle_event(:cast, :repeat, _, _), do: :repeat_state_and_data
  def handle_event({:call, from}, :sync, _, _), do: {:keep_state_and_data, [{:reply, from, :ok}]}
end

seen = fn seen ->
  receive do
    {:enter, old, state} -> ["#{old}->#{state}" | seen.(seen)]
  after
    0 -> []
  end
end

runs = String.to_integer(List.first(System.argv()) || "200")
IO.puts("OTP #{System.otp_release()}, #{runs} runs: the state enter calls")

for _ <- 1..runs do
  {:ok, pid} = :gen_statem.start_link(Repeat, self(), [])
  :gen_statem.cast(pid, :go)
  :ok = :gen_statem.call(pid, :sync)
  first = seen.(seen)
  :gen_statem.cast(pid, :repeat)
  :ok = :gen_statem.call(pid, :sync)
  {first, seen.(seen)}
end
|> Enum.frequencies()
|> Enum.each(fn {{first, then}, n} ->
  IO.puts(
    "#{n}: start and :go #{Enum.join(first, " ")}; repeat_state after an event #{Enum.join(then, " ")}"
  )
end)
