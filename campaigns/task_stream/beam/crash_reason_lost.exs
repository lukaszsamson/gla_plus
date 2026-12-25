# elixir crash_reason_lost.exs [SECONDS_PER_ROW]   (default 15)
# elixir --erl "+hmqd off_heap" crash_reason_lost.exs
#
# In the model with async_signals: true a task that ends with exit(:boom) is
# reported as {:exit, :noproc}: the caller's work reaches the task before the
# helper's monitor request does (Elixir 1.19, 1.20; 1.21 changed the code for
# it). Does the BEAM show it?
seconds = String.to_integer(List.first(System.argv()) || "15")
:logger.set_primary_config(:level, :none)
{:ok, _} = Task.Supervisor.start_link(name: Sup)
IO.puts("Elixir #{System.version()}, OTP #{System.otp_release()}")

defmodule Lost do
  def boom(_), do: exit(:boom)
  def stream(:linked), do: Task.async_stream(1..4, Lost, :boom, [])
  def stream(:nolink), do: Task.Supervisor.async_stream_nolink(Sup, 1..4, Lost, :boom, [])

  def loop(kind, stop, acc) do
    if System.monotonic_time(:millisecond) > stop do
      acc
    else
      loop(kind, stop, Enum.reduce(stream(kind), acc, &count/2))
    end
  end

  defp count({:exit, reason}, acc), do: Map.update(acc, reason, 1, &(&1 + 1))
end

for kind <- [:linked, :nolink] do
  stop = System.monotonic_time(:millisecond) + seconds * 1000

  1..8
  |> Enum.map(fn _ ->
    Task.async(fn ->
      Process.flag(:trap_exit, true)
      Lost.loop(kind, stop, %{})
    end)
  end)
  |> Task.await_many(:infinity)
  |> Enum.reduce(%{}, &Map.merge(&1, &2, fn _, a, b -> a + b end))
  |> IO.inspect(label: "#{kind}: exits of tasks that exit(:boom)")
end
