# elixir event_timeout_update.exs [RUNS]
#
# {:timeout, :update, content} is documented to give a running event timeout
# new content "without affecting the time of expiry". Whatever event the
# callback handles has already cancelled the event timeout, so there is never
# one that runs: the event comes at once. The other two kinds do as they say.
defmodule Update do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init({owner, kind}), do: {:ok, :a, {owner, kind}, [{kind, 200, :old}]}

  def handle_event(:cast, :update, :a, {owner, kind}) do
    send(owner, {:updated, now()})
    {:keep_state_and_data, [{kind, :update, :new}]}
  end

  def handle_event(kind, content, :a, {owner, kind}) do
    send(owner, {content, now()})
    :keep_state_and_data
  end

  defp now, do: System.monotonic_time(:millisecond)
end

runs = String.to_integer(List.first(System.argv()) || "200")

IO.puts(
  "OTP #{System.otp_release()}, #{runs} runs a row; a timeout of 200 ms, updated after 50 ms"
)

for kind <- [:timeout, :state_timeout, {:timeout, :name}] do
  1..runs
  |> Task.async_stream(
    fn _ ->
      {:ok, pid} = :gen_statem.start_link(Update, {self(), kind}, [])
      Process.sleep(50)
      :gen_statem.cast(pid, :update)
      at = receive(do: ({:updated, t} -> t))
      {content, t} = receive(do: ({c, t} when c in [:old, :new] -> {c, t}))
      {content, if(t - at < 75, do: :at_once, else: :at_its_time)}
    end,
    max_concurrency: 50
  )
  |> Enum.frequencies_by(&elem(&1, 1))
  |> then(&IO.puts("#{inspect(kind)}: #{inspect(&1)}"))
end
