defmodule Fix.SpawnOptions do
  @moduledoc false

  def priority do
    :erlang.spawn_opt(fn -> :ok end, [:link, {:priority, :high}])
    :ok
  end

  def tagged do
    {_pid, ref} = :erlang.spawn_opt(fn -> :ok end, monitor: [tag: :mine])

    receive do
      {:mine, ^ref, :process, _, _} -> :ok
    end
  end

  def idle, do: :ok

  defp caught(start) do
    start.()
    :started
  catch
    :error, reason -> reason
  end

  def invalid do
    [
      caught(fn -> :erlang.spawn_opt(fn -> :ok end, [:link | :bad]) end),
      caught(fn -> Process.spawn(__MODULE__, :idle, [], :monitor) end),
      caught(fn -> :erlang.spawn_opt(__MODULE__, :idle, [], [{:monitor, []} | false]) end),
      caught(fn -> Process.spawn(fn -> :ok end, monitor: [{:tag, :ok} | :bad]) end),
      caught(fn -> :erlang.spawn_opt(fn -> :ok end, monitor: [alias: :bad]) end),
      caught(fn -> Process.spawn(__MODULE__, :idle, [], monitor: [:bad]) end),
      caught(fn -> Process.spawn(fn -> :ok end, monitor: [{:tag}]) end),
      caught(fn -> :erlang.spawn_opt(fn -> :ok end, monitor: [tag: 1, alias: false]) end),
      caught(fn -> Process.spawn(fn -> :ok end, link: [:priority | :bad]) end),
      caught(fn -> Process.spawn(fn -> :ok end, scheduler: 1025) end),
      caught(fn -> Process.spawn(fn -> :ok end, fullsweep_after: 1_152_921_504_606_846_976) end),
      caught(fn -> Process.spawn(fn -> :ok end, min_heap_size: 500, max_heap_size: 300) end),
      caught(fn -> Process.spawn(fn -> :ok end, min_heap_size: 400, max_heap_size: 500) end),
      caught(fn -> Process.spawn(fn -> :ok end, max_heap_size: %{size: %{size: 0}}) end),
      caught(fn -> Process.spawn(fn -> :ok end, max_heap_size: %{size: 1}) end)
    ]
  end

  def dynamic(opts, monitor) do
    [
      caught(fn -> :erlang.spawn_opt(fn -> :ok end, opts) end),
      caught(fn -> Process.spawn(__MODULE__, :idle, [], opts) end),
      caught(fn -> Process.spawn(fn -> :ok end, monitor: monitor) end),
      caught(fn -> :erlang.spawn_opt(__MODULE__, :idle, [], monitor: monitor) end)
    ]
  end

  def priority_monitor do
    caught(fn -> Process.spawn(fn -> :ok end, monitor: [:priority]) end)
  end

  def priority_link do
    caught(fn -> Process.spawn(__MODULE__, :idle, [], link: [:priority]) end)
  end

  def repeated_heap do
    caught(fn -> Process.spawn(fn -> :ok end, max_heap_size: 1, max_heap_size: 0) end)
  end
end
