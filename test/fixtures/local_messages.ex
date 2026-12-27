defmodule Fix.LocalMessages do
  @moduledoc false
  # Programs of step 200: in which order messages and signals inside one node
  # arrive (async_signals: :all). Each gives what its process got, in order.

  defp two do
    first = receive(do: (m -> what(m)))
    second = receive(do: (m -> what(m)))
    {first, second}
  end

  defp what({:EXIT, _, reason}), do: {:exit, reason}
  defp what({:DOWN, _, _, _, reason}), do: {:down, reason}
  defp what({:"$gen_cast", m}), do: m
  defp what({:answer, m}), do: m
  defp what(m), do: m

  # straight, and afterwards by a third process
  def relay do
    me = self()
    relay = spawn(fn -> receive(do: (m -> send(me, m))) end)

    spawn(fn ->
      send(me, :direct)
      send(relay, :relayed)
    end)

    two()
  end

  # ... to a name, and as a cast
  def relay_named do
    me = self()
    Process.register(me, :local_messages)
    relay = spawn(fn -> receive(do: (m -> GenServer.cast(me, m))) end)

    spawn(fn ->
      send(:local_messages, :direct)
      send(relay, :relayed)
    end)

    two()
  end

  def two_senders do
    me = self()
    spawn(fn -> send(me, :a) end)
    spawn(fn -> send(me, :b) end)
    two()
  end

  def one_sender do
    me = self()

    spawn(fn ->
      send(me, 1)
      send(me, 2)
    end)

    two()
  end

  # a message, then an exit signal of the same process
  def exit_same do
    Process.flag(:trap_exit, true)
    me = self()

    spawn(fn ->
      send(me, :m)
      Process.exit(me, :bye)
    end)

    two()
  end

  # a message, then the death of its sender: a link, and a monitor
  def link_same do
    Process.flag(:trap_exit, true)
    me = self()
    spawn_link(fn -> send(me, :m) end)
    two()
  end

  def down_same do
    me = self()

    spawn_monitor(fn ->
      receive(do: (:go -> send(me, :m)))
    end)
    |> elem(0)
    |> send(:go)

    two()
  end

  # a message, then an exit signal that another process sends after it
  def exit_other do
    Process.flag(:trap_exit, true)
    me = self()
    other = spawn(fn -> receive(do: (:go -> Process.exit(me, :bye))) end)

    spawn(fn ->
      send(me, :m)
      send(other, :go)
    end)

    two()
  end

  # to itself, then a message that another process sends after it
  def to_self do
    me = self()
    other = spawn(fn -> receive(do: (:go -> send(me, :other))) end)
    send(me, :mine)
    send(other, :go)
    two()
  end

  # the answer of a call, and then the DOWN of a process that ends after it
  def reply_down do
    # (:watched comes behind the monitor, so the DOWN is never :noproc)
    worker = spawn(fn -> receive(do: (:watched -> receive(do: (:go -> :ok)))) end)
    Process.monitor(worker)
    send(worker, :watched)
    server = spawn(fn -> receive(do: ({:ask, from} -> answer(from, worker))) end)
    send(server, {:ask, {self(), :answer}})
    two()
  end

  defp answer(from, worker) do
    GenServer.reply(from, :reply)
    send(worker, :go)
  end
end

defmodule Fix.LocalMessages.Server do
  @moduledoc false
  use GenServer

  def init(worker), do: {:ok, worker}

  # stop: the answer and the DOWN are of one process
  def handle_call(:stop, _, worker), do: {:stop, :normal, :stopped, worker}

  # the DOWN of the worker, and the answer that is given before it ends
  def handle_call(:end_worker, _, worker), do: {:reply, :told, worker, {:continue, :end}}

  def handle_continue(:end, worker) do
    send(worker, :go)
    {:noreply, worker}
  end

  # what is there when the call has its answer
  def stop_call do
    {:ok, s} = GenServer.start(__MODULE__, nil)
    ref = Process.monitor(s)
    answer = GenServer.call(s, :stop)
    receive(do: ({:DOWN, ^ref, _, _, reason} -> {answer, reason}))
  end

  def worker_call do
    worker = spawn(fn -> receive(do: (:go -> :ok)) end)
    ref = Process.monitor(worker)
    {:ok, s} = GenServer.start(__MODULE__, worker)
    answer = GenServer.call(s, :end_worker)

    down =
      receive do
        {:DOWN, ^ref, _, _, _} -> :down
      after
        0 -> :not_yet
      end

    {answer, down}
  end
end
