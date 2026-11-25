# receive in ordinary process code.
defmodule Fix.Echo do
  use GenServer
  def init(_), do: {:ok, nil}

  # answers with plain messages, in the order given
  def handle_cast({:say, to, msgs}, s) do
    Enum.each(msgs, fn m -> send(to, m) end)
    {:noreply, s}
  end

  def handle_cast(:crash, _s), do: exit(:boom)
  def handle_call(:ping, _from, s), do: {:reply, :pong, s}
end

defmodule Fix.Receiver do
  # the oldest message of any shape
  def first(echo) do
    GenServer.cast(echo, {:say, self(), [:a, :b]})

    receive do
      m -> m
    end
  end

  # selective: {:want, _} is taken although :noise arrived first, and
  # :noise stays in the mailbox for the second receive
  def selective(echo) do
    GenServer.cast(echo, {:say, self(), [:noise, {:want, 1}]})

    x =
      receive do
        {:want, n} -> n
      end

    y =
      receive do
        other -> other
      end

    {x, y}
  end

  # guards, and a pinned variable
  def guarded(echo) do
    ref = make_ref()
    GenServer.cast(echo, {:say, self(), [{:n, 0}, {make_ref(), :other}, {:n, 5}, {ref, :mine}]})

    big =
      receive do
        {:n, n} when n > 3 -> n
      end

    mine =
      receive do
        {^ref, what} -> what
      end

    {big, mine}
  end

  # `after`: the timeout branch can be taken only while nothing matches
  def with_timeout(echo) do
    GenServer.cast(echo, {:say, self(), [:late]})

    receive do
      :late -> :got_it
    after
      100 -> :gave_up
    end
  end

  def poll do
    receive do
      m -> {:found, m}
    after
      0 -> :empty
    end
  end

  # what Task.await and GenServer.call do by hand: monitor, then wait for
  # the answer or the DOWN message
  def monitored(echo, crash?) do
    ref = Process.monitor(echo)
    if crash?, do: GenServer.cast(echo, :crash), else: GenServer.cast(echo, {:say, self(), [:hi]})

    receive do
      :hi -> :answered
      {:DOWN, ^ref, :process, _pid, reason} -> {:down, reason}
    end
  end

  # a timer started by the process itself
  def sleepy do
    ref = Process.send_after(self(), :wake, 50)

    receive do
      :wake -> {:woke, is_reference(ref)}
    end
  end

  # nothing will ever arrive
  def stuck do
    receive do
      :never -> :ok
    end
  end
end
