Code.require_file("handoff.ex", __DIR__)

defmodule Waiters do
  def queued(expected) do
    {_, %{key: queue}, _} = :sys.get_state(Campaign.Index.PIDPartition0)

    unless Enum.map(:queue.to_list(queue), &elem(&1, 0)) == expected do
      Process.sleep(1)
      queued(expected)
    end
  end
end

:reused = Task.await(Task.async(fn -> Campaign.Handoff.run(&Waiters.queued/1) end), 5000)
