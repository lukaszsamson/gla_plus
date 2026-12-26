# elixir two_deaths.exs [N]   (default 2000)
#
# Two children a, b (in this order) with max_restarts: 1 end at the same time.
# rest_for_one: if the supervisor hears of a first, both are started again and
# that is one restart. If it hears of b first there are two, and it gives up.
# one_for_all: always one restart. One row for each order of telling them.
n = String.to_integer(List.first(System.argv()) || "2000")

defmodule Two do
  def child, do: {:ok, spawn_link(fn -> receive(do: (:end -> exit(:boom))) end)}
  def init(arg), do: {:ok, arg}

  def round(strategy, order) do
    Process.flag(:trap_exit, true)
    children = for id <- [:a, :b], do: %{id: id, start: {__MODULE__, :child, []}}

    {:ok, sup} =
      :supervisor.start_link(
        __MODULE__,
        {%{strategy: strategy, intensity: 1, period: 5}, children}
      )

    pids = for {id, pid, _, _} <- Supervisor.which_children(sup), into: %{}, do: {id, pid}
    for id <- order, do: send(pids[id], :end)

    receive do
      {:EXIT, ^sup, :shutdown} -> :gave_up
    after
      50 ->
        Supervisor.stop(sup)
        :survived
    end
  end
end

:logger.set_primary_config(:level, :none)
IO.puts("Elixir #{System.version()}, OTP #{:erlang.system_info(:otp_release)}")

for strategy <- [:rest_for_one, :one_for_all], order <- [[:a, :b], [:b, :a]] do
  1..n
  |> Task.async_stream(fn _ -> Two.round(strategy, order) end,
    max_concurrency: 40,
    timeout: 60_000
  )
  |> Enum.frequencies_by(fn {:ok, r} -> r end)
  |> IO.inspect(label: "#{strategy}, told in the order #{inspect(order)}")
end
