defmodule Fix.SpawnMFA do
  def echo(parent), do: send(parent, {:reply, self()})

  defp caught(start) do
    start.()
    :spawned
  catch
    :error, reason -> reason
  end

  # A non-list passed through a variable used to start a child that
  # crashed with badarg. No child is born in any of these calls.
  def invalid(bad) do
    [
      caught(fn -> :erlang.spawn_opt(__MODULE__, :echo, bad, monitor: [tag: :t]) end),
      caught(fn -> :erlang.spawn_opt(__MODULE__, :echo, [self() | bad], [:monitor]) end),
      caught(fn -> Process.spawn(__MODULE__, :echo, bad, [:link]) end),
      caught(fn -> spawn(bad, :echo, [self()]) end),
      caught(fn -> spawn_link(__MODULE__, bad, [self()]) end),
      caught(fn -> spawn_monitor(__MODULE__, :echo, bad) end),
      caught(fn -> :proc_lib.spawn(__MODULE__, :echo, bad) end),
      caught(fn -> :proc_lib.spawn_link(bad, :echo, [self()]) end)
    ]
  end

  defp mark(key, value) do
    Process.put(:order, [key | Process.get(:order, [])])
    value
  end

  def repeated_monitor(tag) do
    {pid, ref} =
      :erlang.spawn_opt(__MODULE__, :echo, [self()], monitor: [tag: :done], monitor: [tag: :done])

    receive do: ({:reply, ^pid} -> :ok)
    receive do: ({^tag, ^ref, :process, ^pid, :normal} -> :ok)

    receive do
      {_, _, :process, ^pid, _} -> :extra
    after
      0 -> :one
    end
  end

  def invalid_options(n) do
    Process.put(:order, [])
    result = caught(fn -> :erlang.spawn_opt(mark(:fun, fn -> n end), [:unknown]) end)
    {result, Process.get(:order)}
  end

  def ordered(valid) do
    {m, f} = {__MODULE__, :echo}
    caller = self()

    result =
      try do
        {pid, ref} =
          :erlang.spawn_opt(
            mark(:module, m),
            mark(:function, f),
            mark(:args, if(valid, do: [self()], else: 0)),
            monitor: [tag: mark(:tag, {:done, self()})]
          )

        receive do: ({:reply, ^pid} -> :ok)
        receive do: ({{:done, ^caller}, ^ref, :process, ^pid, :normal} -> :ok)
      catch
        :error, reason -> reason
      end

    {result, Process.get(:order)}
  end
end
