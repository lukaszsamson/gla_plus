defmodule Fix.ReplayResults do
  def fail(reason), do: exit(reason)
  def value(value), do: value

  def ready(peer) do
    send(peer, :ready)
    :returned
  end

  def stop(peer, reason) do
    receive do: (:ready -> :ok)
    Process.sleep(1)
    Process.exit(peer, reason)
  end

  def never(_view), do: false

  def uncaught, do: Process.unregister(:absent)

  def rescued do
    value =
      try do
        Process.unregister(:absent)
      rescue
        ArgumentError -> :badarg
      end

    send(self(), value)
  end

  def calls(peer) do
    :badarg = caught(fn -> :pg.which_groups(:absent) end)
    {:noproc, _} = caught(fn -> :pg.join(:absent, :group, self()) end)
    {:nolocal, ^peer} = caught(fn -> :pg.join(:group, peer) end)
    :function_clause = caught(fn -> :pg.join(:group, [self() | self()]) end)
    {:nolocal, ^peer} = caught(fn -> :pg.leave(:group, [peer | :tail]) end)
    :function_clause = caught(fn -> :global.register_name(:test, :bad_pid) end)
    :function_clause = caught(fn -> :global.re_register_name(:test, self(), :bad_method) end)
    send(self(), :caught)
  end

  defp caught(fun) do
    fun.()
  catch
    _, reason -> reason
  end

  def no_scope, do: :pg.which_groups(:absent)
end
