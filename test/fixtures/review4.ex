# Fixtures for the fourth review round.
defmodule Fix.R4 do
  # A timer that is started and cancelled: it can fire in between.
  def start_cancel do
    ref = Process.send_after(self(), :tick, 10)
    Process.cancel_timer(ref)

    receive do
      :tick -> raise "the timer fired before it was cancelled"
    after
      0 -> :ok
    end
  end

  # cancel_timer(ref, async: true) answers with a message
  def cancel_async do
    ref = :erlang.start_timer(1000, self(), :t)
    :ok = :erlang.cancel_timer(ref, async: true)

    receive do
      {:cancel_timer, ^ref, false} -> :fired
      {:cancel_timer, ^ref, left} when is_integer(left) -> :cancelled
    end
  end

  def cancel_async_nothing do
    ref = make_ref()
    :ok = :erlang.cancel_timer(ref, async: true)

    receive do
      {:cancel_timer, ^ref, result} -> result
    end
  end

  # Two writers on one public table; `how` is how each reads and writes.
  def bump_owner(other, how) do
    :ets.new(:cnt, [:named_table, :public])
    :ets.insert(:cnt, {:n, 0})
    send(other, :go)
    bump(how)

    receive do
      :bumped -> :ets.lookup_element(:cnt, :n, 2)
    end
  end

  def bump_other(owner, how) do
    receive do
      :go -> :ok
    end

    bump(how)
    send(owner, :bumped)
    :ok
  end

  # read and write inside one protected part
  defp bump(:in_try) do
    try do
      n = :ets.lookup_element(:cnt, :n, 2)
      :ets.insert(:cnt, {:n, n + 1})
    rescue
      ArgumentError -> :gone
    end
  end

  # read and write inside one closure that a library function calls
  defp bump(:in_fun) do
    run_it(fn ->
      n = :ets.lookup_element(:cnt, :n, 2)
      :ets.insert(:cnt, {:n, n + 1})
    end)
  end

  # read in the protected part, write in the `else` part
  defp bump(:try_else) do
    try do
      :ets.lookup_element(:cnt, :n, 2)
    rescue
      ArgumentError -> :gone
    else
      n -> :ets.insert(:cnt, {:n, n + 1})
    end
  end

  # the closure runs inside a library loop: one expression in the model
  defp run_it(f), do: hd(Enum.map([1], fn _ -> f.() end))

  def whereis(srv) do
    ref = Process.monitor(srv)

    before = {
      Process.whereis(:regsrv) == srv,
      GenServer.whereis(srv) == srv,
      :erlang.whereis(:nobodyhere),
      Process.whereis(:nobodyhere),
      try do
        Process.whereis(srv)
      rescue
        ArgumentError -> :badarg
      end
    }

    GenServer.cast(srv, :stop)

    receive do
      {:DOWN, ^ref, _, _, _} -> {before, GenServer.whereis(:regsrv), :erlang.whereis(:regsrv)}
    end
  end

  def leave(reason), do: exit(reason)
end

defmodule Fix.R4.Srv do
  use GenServer
  def init(s), do: {:ok, s}
  def handle_cast(:stop, s), do: {:stop, :normal, s}
end
