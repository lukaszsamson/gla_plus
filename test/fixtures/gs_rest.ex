# The rest of the GenServer protocol: continue, idle timeout, terminate/2,
# call timeouts, the process dictionary.
defmodule Fix.Rest.Cont do
  use GenServer

  # the log is the order in which things happened to the server
  def init(peer), do: {:ok, %{peer: peer, log: [:init]}, {:continue, :load}}

  def handle_continue(:load, s), do: {:noreply, note(s, :loaded)}
  def handle_continue(:after_reply, s), do: {:noreply, note(s, :after_reply)}

  def handle_continue(:twice, s),
    do: {:noreply, note(s, :first), {:continue, :after_reply}}

  def handle_continue(:tell, s) do
    send(s.peer, {:note, :continued})
    {:noreply, note(s, :told)}
  end

  def handle_continue(:stop, s), do: {:stop, :normal, s}

  def handle_call(:log, _from, s), do: {:reply, Enum.reverse(s.log), s}
  def handle_call(:work, _from, s), do: {:reply, :ok, note(s, :work), {:continue, :after_reply}}
  def handle_cast(:twice, s), do: {:noreply, note(s, :cast), {:continue, :twice}}
  def handle_cast(:tell, s), do: {:noreply, s, {:continue, :tell}}
  def handle_cast(:stop, s), do: {:noreply, s, {:continue, :stop}}
  def handle_info(:ping, s), do: {:noreply, note(s, :ping)}

  defp note(s, x), do: %{s | log: [x | s.log]}

  # the first request is in the mailbox before init returns or after:
  # either way the continue runs first
  def first_log(srv), do: GenServer.call(srv, :log)

  def work_then_log(srv) do
    :ok = GenServer.call(srv, :work)
    GenServer.call(srv, :log)
  end

  def cast_ping_log(srv) do
    GenServer.cast(srv, :twice)
    send(srv, :ping)
    GenServer.call(srv, :log)
  end

  def tell(srv) do
    GenServer.cast(srv, :tell)

    receive do
      {:note, x} -> x
    end
  end

  def stop_by_continue(srv) do
    ref = Process.monitor(srv)
    GenServer.cast(srv, :stop)

    receive do
      {:DOWN, ^ref, _, _, reason} -> reason
    end
  end
end

defmodule Fix.Rest.Idle do
  use GenServer
  def init(peer), do: {:ok, %{peer: peer, n: 0}, 50}

  # nothing arrived for a while
  def handle_info(:timeout, s) do
    send(s.peer, {:note, {:idle, s.n}})
    {:noreply, s}
  end

  def handle_cast(:bump, s), do: {:noreply, %{s | n: s.n + 1}, 50}
  def handle_cast(:bump_quiet, s), do: {:noreply, %{s | n: s.n + 1}}
  def handle_call(:n, _from, s), do: {:reply, s.n, s, :hibernate}

  def wait_idle do
    receive do
      {:note, x} -> x
    end
  end

  def bump_then_wait(srv) do
    GenServer.cast(srv, :bump)
    wait_idle()
  end
end

defmodule Fix.Rest.Term do
  use GenServer
  def init(peer), do: {:ok, %{peer: peer, n: 0}}

  def handle_call(:bump, _from, s), do: {:reply, :ok, %{s | n: s.n + 1}}
  def handle_call(:stop, _from, s), do: {:stop, :normal, :bye, %{s | n: s.n + 100}}
  def handle_call(:leave, _from, _s), do: exit(:leaving)
  def handle_call(:thrown, _from, s), do: throw({:reply, :thrown, s})
  def handle_cast(:stop, s), do: {:stop, :shutdown, s}
  def handle_cast(:crash, s), do: :erlang.error({:crashed, s.n})

  # tells the peer why it ends and what its state was
  def terminate(reason, s) do
    send(s.peer, {:note, {:terminated, class(reason), s.n}})
    :ok
  end

  defp class(:normal), do: :normal
  defp class(:shutdown), do: :shutdown
  defp class(:leaving), do: :leaving
  defp class(_), do: :error

  def note do
    receive do
      {:note, x} -> x
    end
  end

  def stop_by_call(srv) do
    :ok = GenServer.call(srv, :bump)
    :bye = GenServer.call(srv, :stop)
    note()
  end

  def stop_by_cast(srv) do
    GenServer.cast(srv, :stop)
    note()
  end

  def crash(srv) do
    GenServer.cast(srv, :crash)
    note()
  end

  def leave(srv) do
    r =
      try do
        GenServer.call(srv, :leave)
      catch
        :exit, _ -> :exit
      end

    {r, note()}
  end

  def thrown(srv), do: GenServer.call(srv, :thrown)
end

# A server whose terminate/2 itself fails.
defmodule Fix.Rest.BadTerm do
  use GenServer
  def init(_), do: {:ok, nil}
  def handle_cast(:stop, s), do: {:stop, :normal, s}
  def terminate(_reason, _s), do: exit(:terminate_failed)

  def stop(srv) do
    ref = Process.monitor(srv)
    GenServer.cast(srv, :stop)

    receive do
      {:DOWN, ^ref, _, _, reason} -> reason
    end
  end
end

defmodule Fix.Rest.Slow do
  use GenServer
  def init(n), do: {:ok, n}

  # answers only after it was told to go on
  def handle_call(:slow_bump, _from, n) do
    receive do
      :go -> :ok
    end

    {:reply, n + 1, n + 1}
  end

  def handle_call(:n, _from, n), do: {:reply, n, n}

  # the call may time out; the request is carried out all the same
  def bump_with_timeout(srv) do
    r =
      try do
        GenServer.call(srv, :slow_bump, 20)
      catch
        :exit, {:timeout, _} -> :timeout
      end

    send(srv, :go)
    n = GenServer.call(srv, :n, :infinity)

    # the answer to the call that timed out does not arrive later
    stray =
      receive do
        m -> {:stray, m}
      after
        0 -> :none
      end

    {r, n, stray}
  end

  def go(srv) do
    send(srv, :go)
    :ok
  end

  def bump_uncaught(srv), do: GenServer.call(srv, :slow_bump, 20)
end

defmodule Fix.Rest.Dict do
  def put_get do
    a = Process.put(:k, 1)
    b = Process.put(:k, 2)
    c = Process.get(:k)
    d = Process.get(:missing)
    e = Process.get(:missing, :default)
    f = Process.delete(:k)
    g = Process.get(:k)
    {a, b, c, d, e, f, g}
  end

  def erlang_forms do
    a = :erlang.put(:k, 1)
    b = :erlang.get(:k)
    c = :erlang.get(:missing)
    d = :erlang.erase(:k)
    e = :erlang.erase(:k)
    {a, b, c, d, e}
  end

  # every process has its own
  def mine(peer, v) do
    Process.put(:v, v)
    send(peer, :ready)

    receive do
      :ready -> Process.get(:v)
    end
  end
end

defmodule Fix.Rest.DictSrv do
  use GenServer

  def init(_) do
    Process.put(:calls, 0)
    {:ok, nil}
  end

  def handle_call(:count, _from, s) do
    n = Process.get(:calls) + 1
    Process.put(:calls, n)
    {:reply, n, s}
  end

  def twice(srv), do: {GenServer.call(srv, :count), GenServer.call(srv, :count)}
end
