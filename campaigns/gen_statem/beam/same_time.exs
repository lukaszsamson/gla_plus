# elixir same_time.exs [RUNS]
#
# Three named timeouts with the same time in one list of actions. "Actions are
# executed in the containing list order": with the time 0 the events come in
# that order, with any other time in the opposite one (gen_statem starts the
# timers from the end of the list).
defmodule Same do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function

  def init({owner, time}),
    do: {:ok, :a, owner, for(name <- [:first, :second, :third], do: {{:timeout, name}, time, 0})}

  def handle_event({:timeout, name}, 0, :a, owner) do
    send(owner, name)
    :keep_state_and_data
  end
end

runs = String.to_integer(List.first(System.argv()) || "2000")
IO.puts("OTP #{System.otp_release()}, #{runs} runs a row: the order of the events")

for time <- [0, 1, 20] do
  1..runs
  |> Task.async_stream(
    fn _ ->
      {:ok, _} = :gen_statem.start_link(Same, {self(), time}, [])
      for _ <- 1..3, do: receive(do: (name -> name))
    end,
    max_concurrency: 20
  )
  |> Enum.frequencies_by(&elem(&1, 1))
  |> then(&IO.puts("#{time} ms: #{inspect(&1)}"))
end
