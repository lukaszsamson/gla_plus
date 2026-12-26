defmodule DS.Flush do
  def run do
    {pid, ref} =
      :erlang.spawn_opt(fn -> receive do: (:go -> :ok) end, monitor: [tag: :event])

    # The worker is alive. Removing its monitor cannot flush a DOWN.
    send(self(), {:event, ref, :progress, pid, :started})
    true = Process.demonitor(ref, [:flush, :info])
    send(pid, :go)
    active = drain(ref)

    # After consuming a DOWN, flush removes only the first matching
    # five-tuple, even if its first element differs from the tag.
    {child, gone} = :erlang.spawn_opt(fn -> :ok end, monitor: [tag: :event])
    receive do: ({:event, ^gone, :process, ^child, :normal} -> :ok)
    send(self(), {:other, gone, :progress, child, :first})
    send(self(), {:event, gone, :progress, child, :second})
    send(self(), {:event, gone, :progress, child, :third})
    false = Process.demonitor(gone, [:flush, :info])
    {active, drain(gone)}
  end

  defp drain(ref) do
    receive do
      {_, ^ref, :progress, _, item} -> [item | drain(ref)]
    after
      0 -> []
    end
  end

  def as_on_beam(view), do: view.result.c1 == {:ok, {[:started], [:second, :third]}}
end
