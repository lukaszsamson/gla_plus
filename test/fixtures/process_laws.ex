defmodule Fix.ProcessLaws do
  # The first start is a helper. It is already gone when either worker starts.
  def first(mode) do
    spawn_monitor(fn -> :ok end)
    down()
    {a, _} = spawn_monitor(fn -> :ok end)

    first =
      case mode do
        :serial ->
          pid = down()
          spawn_monitor(fn -> :ok end)
          pid

        :parallel ->
          spawn_monitor(fn -> :ok end)
          down()
      end

    down()
    if first == a, do: :a, else: :b
  end

  defp down do
    receive do
      {:DOWN, _, :process, pid, :normal} -> pid
    end
  end
end
