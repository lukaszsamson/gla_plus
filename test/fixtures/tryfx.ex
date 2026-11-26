# try around code with effects.
defmodule Fix.TryFx do
  # a call to a server that stops without answering
  def call_stopping(srv) do
    try do
      GenServer.call(srv, :stop_now)
    catch
      :exit, _ -> :caught
    end
  end

  # a call to a server that is gone already
  def call_gone(srv) do
    ref = Process.monitor(srv)
    GenServer.cast(srv, :stop)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end

    try do
      GenServer.call(srv, :n)
    catch
      :exit, _ -> :caught
    end
  end

  # the same, and the handler does not take exits: the process ends
  def call_gone_uncaught(srv) do
    ref = Process.monitor(srv)
    GenServer.cast(srv, :stop)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end

    try do
      GenServer.call(srv, :n)
    catch
      :throw, _ -> :caught
    end
  end

  # send to a name nobody has
  def send_nobody do
    try do
      send(:tryfx_nobody, :hello)
      :sent
    rescue
      ArgumentError -> :badarg
    end
  end

  # a throw after a receive and a send
  def receive_throw(peer) do
    try do
      send(peer, {:ask, self()})

      receive do
        {:answer, x} -> throw({:got, x})
      end
    catch
      {:got, x} -> {:caught, x}
    end
  end

  def answerer(x) do
    receive do
      {:ask, from} -> send(from, {:answer, x})
    end

    :answered
  end

  # after: runs on both ways out, and its sends are in order
  def with_after(peer, fail?) do
    try do
      send(peer, {:note, 1})
      if fail?, do: throw(:failed)
      send(peer, {:note, 2})
      :fine
    catch
      :failed -> :failed
    after
      send(peer, {:note, :after})
    end
  end

  def notes(n, acc) when n == 0, do: Enum.reverse(acc)

  def notes(n, acc) do
    receive do
      {:note, x} -> notes(n - 1, [x | acc])
    end
  end

  # the inner handler does not match: the outer one takes it
  def nested(srv) do
    try do
      try do
        GenServer.call(srv, :n)
        send(:tryfx_nobody, :hello)
        :sent
      catch
        :throw, _ -> :inner
      end
    rescue
      ArgumentError -> :outer
    end
  end

  # a loop that tries each server and notes which ones answered
  def ask_each([], acc), do: Enum.reverse(acc)

  def ask_each([srv | rest], acc) do
    r =
      try do
        GenServer.call(srv, :n)
      catch
        :exit, _ -> :down
      end

    ask_each(rest, [r | acc])
  end

  def stop_then_ask(servers, victim) do
    ref = Process.monitor(victim)
    GenServer.cast(victim, :stop)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end

    ask_each(servers, [])
  end

  # an error raised by ordinary code after an effect in the protected part
  def raise_after_send(peer) do
    try do
      send(peer, {:note, 1})
      :erlang.error(:boom)
    rescue
      e in ErlangError -> {:rescued, e.original}
    end
  end

  # a loop with effects whose closure raises midway
  def each_until(peer, items) do
    try do
      Enum.each(items, fn x ->
        if x == :stop, do: throw(:stopped)
        send(peer, {:note, x})
      end)

      :all
    catch
      :stopped -> :stopped
    end
  end

  # exit/1 in the protected part, caught as an exit
  def exit_inside(peer) do
    try do
      send(peer, {:note, 1})
      exit(:leaving)
    catch
      :exit, reason -> {:exit, reason}
    end
  end

  # link to a process that is gone
  def link_gone(srv) do
    ref = Process.monitor(srv)
    GenServer.cast(srv, :stop)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end

    try do
      Process.link(srv)
      :linked
    rescue
      _ -> :noproc
    catch
      :exit, _ -> :exit
    end
  end

  # the recursive call is inside the try: not a last call
  def deep(0), do: :done

  def deep(n) do
    try do
      send(self(), n)
      deep(n - 1)
    catch
      _, _ -> :caught
    end
  end
end

defmodule Fix.TryFx.Srv do
  use GenServer
  def init(n), do: {:ok, n}
  def handle_call(:n, _from, n), do: {:reply, n, n}
  def handle_call(:stop_now, _from, n), do: {:stop, :normal, n}
  def handle_cast(:stop, n), do: {:stop, :normal, n}
end

# a server whose callback protects a call to another server
defmodule Fix.TryFx.Front do
  use GenServer
  def init(back), do: {:ok, back}

  def handle_call(:get, _from, back) do
    r =
      try do
        {:ok, GenServer.call(back, :n)}
      catch
        :exit, _ -> :unavailable
      end

    {:reply, r, back}
  end

  def get_twice(front, back) do
    a = GenServer.call(front, :get)
    GenServer.cast(back, :stop)
    b = GenServer.call(front, :get)
    {a, b}
  end
end
