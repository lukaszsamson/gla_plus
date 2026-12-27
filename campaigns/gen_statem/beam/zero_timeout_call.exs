# elixir zero_timeout_call.exs [CALLS]
#
# A call with the timeout 0 can get its reply. The model has both ends
# (scenario r_zero_timeout); 400 runs with a fresh machine show only the timeout.
defmodule Zero do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(_), do: {:ok, :a, 0}
  def handle_event({:call, f}, _, _, _), do: {:keep_state_and_data, [{:reply, f, 1}]}
end

calls = String.to_integer(List.first(System.argv()) || "200000")
{:ok, p} = :gen_statem.start_link(Zero, 0, [])

for _ <- 1..calls do
  try do
    :gen_statem.call(p, :q, 0)
    :reply
  catch
    :exit, _ -> :timeout
  end
end
|> Enum.frequencies()
|> IO.inspect(label: "OTP #{System.otp_release()}, #{calls} calls")
