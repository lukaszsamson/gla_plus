# Review round 8: Task.async_stream at its edges, and an alias message
# that a selective receive has passed.
defmodule Fix.R8.Srv do
  use GenServer
  def init(s), do: {:ok, s}

  def handle_call({:ping, alias}, _from, s) do
    send(alias, :side_msg)
    {:reply, :ok, s}
  end

  def handle_call({:add, v}, _from, n), do: {:reply, :ok, n + v}
  def handle_call(:get, _from, n), do: {:reply, n, n}
end

defmodule Fix.R8.Init do
  use GenServer

  def init(alias) do
    send(alias, :from_init)
    {:ok, nil}
  end
end

defmodule Fix.R8 do
  # a lazy input whose third element raises; only one result is taken
  def lazy_take do
    Stream.map([1, 2, 3], fn x -> if x == 3, do: raise("third"), else: x end)
    |> Task.async_stream(fn x -> x end, max_concurrency: 1)
    |> Enum.take(1)
  end

  def zero do
    [1, 2] |> Task.async_stream(fn x -> x end, max_concurrency: 0) |> Enum.to_list()
  rescue
    ArgumentError -> :argument_error
  end

  # a task that never answers, with a finite timeout
  def timeout do
    [1]
    |> Task.async_stream(fn _ -> receive(do: (:never -> :ok)) end,
      max_concurrency: 1,
      timeout: 10
    )
    |> Enum.to_list()
  catch
    :exit, {:timeout, _} -> :timeout
  end

  # ... and with on_timeout: :kill_task only the task ends
  def kill_task do
    [1, 2]
    |> Task.async_stream(
      fn x -> if x == 1, do: receive(do: (:never -> :ok)), else: x end,
      max_concurrency: 1,
      timeout: 1000,
      on_timeout: :kill_task
    )
    |> Enum.to_list()
  end

  def zip do
    Process.flag(:trap_exit, true)

    [7]
    |> Task.async_stream(fn _ -> exit(:boom) end,
      max_concurrency: 1,
      timeout: :infinity,
      zip_input_on_exit: true
    )
    |> Enum.to_list()
  end

  # the same for the answer of a start: the server sends in init/1
  def alias_start do
    a = Process.alias()
    {:ok, _} = GenServer.start_link(Fix.R8.Init, a)
    Process.unalias(a)

    receive do
      :from_init -> :got_it
    after
      0 -> :lost
    end
  end

  def six do
    1..6
    |> Task.async_stream(fn x -> x end, max_concurrency: 1, timeout: :infinity)
    |> Enum.to_list()
  end

  def infinity do
    [1, 2]
    |> Task.async_stream(fn x -> x end, max_concurrency: 1, timeout: :infinity)
    |> Enum.to_list()
  end

  # the side message is in the mailbox before the call's reply: the call's
  # receive has passed it, so it is not lost when the alias ends
  def alias_call do
    {:ok, srv} = GenServer.start_link(Fix.R8.Srv, 0)
    a = Process.alias()
    :ok = GenServer.call(srv, {:ping, a})
    Process.unalias(a)

    receive do
      :side_msg -> :got_it
    after
      0 -> :lost
    end
  end

  # a caller that traps exits is killed while its stream's task runs:
  # the task dies too
  def orphan do
    me = self()
    {:ok, srv} = GenServer.start_link(Fix.R8.Srv, 0)

    caller =
      spawn(fn ->
        Process.flag(:trap_exit, true)

        [1]
        |> Task.async_stream(
          fn _ ->
            send(me, {:task, self()})
            receive(do: (:go -> GenServer.call(srv, {:add, 1})))
          end,
          max_concurrency: 1,
          timeout: :infinity
        )
        |> Stream.run()
      end)

    task = receive(do: ({:task, t} -> t))
    ref = Process.monitor(task)
    Process.exit(caller, :kill)

    receive do
      {:DOWN, ^ref, _, _, reason} -> {:task_died, reason, GenServer.call(srv, :get)}
    end
  end

  def sup_stream do
    {:ok, sup} = Task.Supervisor.start_link()

    a =
      Task.Supervisor.async_stream(sup, [1, 2], fn x -> x * 2 end,
        max_concurrency: 2,
        timeout: :infinity
      )
      |> Enum.to_list()

    b =
      Task.Supervisor.async_stream_nolink(
        sup,
        [1, 2],
        fn x -> if x == 1, do: exit(:boom), else: x end,
        max_concurrency: 1,
        timeout: :infinity
      )
      |> Enum.to_list()

    {a, b}
  end
end
