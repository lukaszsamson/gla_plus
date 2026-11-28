# Task.async_stream/3,5: tasks started as the stream is enumerated.
defmodule Fix.AS.Counter do
  use GenServer
  def init(n), do: {:ok, n}
  def handle_call(:get, _from, n), do: {:reply, n, n}
  def handle_call({:set, v}, _from, _n), do: {:reply, :ok, v}
  def handle_call({:add, v}, _from, n), do: {:reply, :ok, n + v}
end

defmodule Fix.AS do
  def double(x), do: x * 2

  def basic do
    [1, 2, 3] |> Task.async_stream(fn x -> x * 2 end, max_concurrency: 2) |> Enum.to_list()
  end

  def mapped do
    1..3
    |> Task.async_stream(&(&1 + 1), max_concurrency: 3)
    |> Enum.map(fn {:ok, v} -> v end)
  end

  def mfa do
    [1, 2] |> Task.async_stream(Fix.AS, :double, [], max_concurrency: 2) |> Enum.to_list()
  end

  # the tasks call a server; the stream is run for that
  def with_server do
    {:ok, c} = GenServer.start_link(Fix.AS.Counter, 0)

    [1, 2]
    |> Task.async_stream(fn x -> GenServer.call(c, {:add, x}) end, max_concurrency: 2)
    |> Stream.run()

    GenServer.call(c, :get)
  end

  # enumeration that stops early: the task that is still running is killed
  def take_one do
    me = self()

    r =
      [1, 2, 3]
      |> Task.async_stream(fn x -> send(me, {:ran, x}) end, max_concurrency: 1)
      |> Enum.take(1)

    {r, receive(do: ({:ran, x} -> x))}
  end

  def unordered do
    [1, 2, 3]
    |> Task.async_stream(fn x -> x end, max_concurrency: 3, ordered: false)
    |> Enum.sort()
  end

  # a task that exits: its caller, which traps exits, gets {:exit, reason}
  def exit_trapped do
    Process.flag(:trap_exit, true)

    [1, 2]
    |> Task.async_stream(fn x -> if x == 1, do: exit(:boom), else: x end, max_concurrency: 1)
    |> Enum.to_list()
  end

  # ... and one that does not trap exits ends with the task's reason
  def exit_kills do
    [1, 2]
    |> Task.async_stream(fn x -> if x == 1, do: exit(:boom), else: x end, max_concurrency: 1)
    |> Enum.to_list()
  end

  # two tasks each read the counter and write it back plus one
  def lost_update do
    {:ok, c} = GenServer.start_link(Fix.AS.Counter, 0)

    [1, 2]
    |> Task.async_stream(
      fn _ ->
        n = GenServer.call(c, :get)
        GenServer.call(c, {:set, n + 1})
      end,
      max_concurrency: 2
    )
    |> Stream.run()

    GenServer.call(c, :get)
  end

  # with one task at a time there is nothing to lose
  def one_at_a_time do
    {:ok, c} = GenServer.start_link(Fix.AS.Counter, 0)

    [1, 2]
    |> Task.async_stream(
      fn _ ->
        n = GenServer.call(c, :get)
        GenServer.call(c, {:set, n + 1})
      end,
      max_concurrency: 1
    )
    |> Stream.run()

    GenServer.call(c, :get)
  end

  def default_concurrency, do: [1] |> Task.async_stream(fn x -> x end) |> Enum.to_list()
end
