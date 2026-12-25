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
end
