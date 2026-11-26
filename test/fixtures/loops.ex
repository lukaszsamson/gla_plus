# Functions with effects that call themselves.
defmodule Fix.Loops do
  # a receive loop with an accumulator
  def collect(0, acc), do: Enum.reverse(acc)

  def collect(n, acc) do
    receive do
      {:item, x} -> collect(n - 1, [x | acc])
    end
  end

  def collector(n) do
    got = collect(n, [])
    {:got, got}
  end

  def feeder(to, items) do
    for x <- items, do: send(to, {:item, x})
    :fed
  end

  # a small server written by hand
  def cell(value) do
    receive do
      {:get, from} ->
        send(from, {:value, value})
        cell(value)

      {:put, v} ->
        cell(v)

      :stop ->
        {:stopped, value}
    end
  end

  def cell_user(cell) do
    send(cell, {:put, 2})
    send(cell, {:get, self()})

    v =
      receive do
        {:value, v} -> v
      end

    send(cell, :stop)
    v
  end

  # calls in a loop
  def ask_all([], acc), do: acc

  def ask_all([srv | rest], acc) do
    n = GenServer.call(srv, :n)
    ask_all(rest, acc + n)
  end

  def asker(servers), do: ask_all(servers, 0)

  # two functions calling each other
  def ping(0, _peer), do: :done

  def ping(n, peer) do
    send(peer, {:ping, self()})
    pong_wait(n, peer)
  end

  defp pong_wait(n, peer) do
    receive do
      :pong -> ping(n - 1, peer)
    end
  end

  def ponger(0), do: :done

  def ponger(n) do
    receive do
      {:ping, from} ->
        send(from, :pong)
        ponger(n - 1)
    end
  end

  # retry: the same request again after a refusal
  def retry(srv, tries) do
    case GenServer.call(srv, :take) do
      :ok -> {:ok, tries}
      :busy when tries < 3 -> retry(srv, tries + 1)
      :busy -> :gave_up
    end
  end

  # not the last call: the rest of the caller waits in a return frame
  def count(0), do: 0

  def count(n) do
    send(self(), n)
    1 + count(n - 1)
  end
end

defmodule Fix.Loops.Num do
  use GenServer
  def init(n), do: {:ok, n}
  def handle_call(:n, _from, n), do: {:reply, n, n}
end

defmodule Fix.Loops.Busy do
  use GenServer
  def init(n), do: {:ok, n}
  def handle_call(:take, _from, 0), do: {:reply, :ok, 0}
  def handle_call(:take, _from, n), do: {:reply, :busy, n - 1}
end
