defmodule Campaign.TaggedMonitor do
  def run do
    {pid, ref} =
      :erlang.spawn_opt(fn -> :ok end, monitor: [tag: {:module_loaded, ModA}])

    receive do
      {{:module_loaded, ModA}, ^ref, :process, ^pid, :normal} -> :loaded
    end
  end

  def loaded(view), do: view.result.c1 == {:ok, :loaded}
end
