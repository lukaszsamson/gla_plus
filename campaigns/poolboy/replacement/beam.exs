alias Replacement.Loans
{{_, _, args}, _} = Code.eval_file(Path.join(__DIR__, "setup.exs"))

defmodule Replacement.Probe do
  def run(args, which, order) do
    {:ok, pool} = :poolboy.start_link(args, [])

    try do
      {lost, survivor} = Loans.fill(pool, which)

      waiter =
        Task.async(fn ->
          if order == :replace, do: Loans.waiter(pool), else: Loans.observe(pool)
        end)

      send(waiter.pid, {:start, self()})

      until_true(fn ->
        case :queue.to_list(elem(:sys.get_state(pool), 3)) do
          [{{pid, _}, _, _}] -> pid == waiter.pid
          _ -> false
        end
      end)

      result =
        if order == :replace do
          true = Process.exit(lost, :kill)
          :recovered = Loans.finish(pool, waiter.pid, lost, survivor)
          :served = Task.await(waiter)
        else
          order_messages(pool, lost, order)
          outcome = Loans.recover(pool, waiter.pid, lost, survivor)
          :returned = Task.await(waiter)
          outcome
        end

      {:monitors, []} = Process.info(pool, :monitors)
      result
    after
      :ok = :poolboy.stop(pool)
    end
  end

  defp order_messages(pool, lost, order) do
    :ok = :sys.suspend(pool)

    try do
      if order == :return_first, do: :ok = :poolboy.checkin(pool, lost)
      # Inject an independent failure. The borrower checks in only once.
      :ok = Task.await(Task.async(fn -> Loans.kill(lost) end))
      exit_msg = {:EXIT, lost, :killed}
      cast = {:"$gen_cast", {:checkin, lost}}
      until_true(fn -> exit_msg in messages(pool) end)
      if order == :exit_first, do: :ok = :poolboy.checkin(pool, lost)
      expected = if order == :return_first, do: [cast, exit_msg], else: [exit_msg, cast]
      ^expected = Enum.filter(messages(pool), &(&1 in [cast, exit_msg]))
      false = Process.alive?(lost)
    after
      :ok = :sys.resume(pool)
    end
  end

  defp messages(pool), do: elem(Process.info(pool, :messages), 1)

  defp until_true(fun, remaining \\ 500)
  defp until_true(_, 0), do: raise("pool did not reach the expected queue or mailbox state")

  defp until_true(fun, remaining) do
    unless fun.() do
      Process.sleep(1)
      until_true(fun, remaining - 1)
    end
  end
end

for which <- [:regular, :overflow],
    {order, expected} <- [replace: :served, exit_first: :fresh, return_first: :dead] do
  result = Task.await(Task.async(fn -> Replacement.Probe.run(args, which, order) end), 15_000)
  IO.inspect(result, label: "BEAM #{which} #{order}")
  ^expected = result
end
