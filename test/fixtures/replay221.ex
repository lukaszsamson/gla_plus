defmodule Fix.Replay221 do
  @moduledoc false
  # Programs whose counterexamples need a message or a signal inside a node to
  # arrive late (async_signals: :all, step 221). Each returns what its process
  # got, in order, and the property is what a hasty reader would expect.

  # ---- the properties

  # what was sent first came first
  def direct_first(view), do: view.result.alice in [:running, {:ok, [:direct, :relayed]}]
  # the worker had ended long before the timer fired
  def down_first(view), do: view.result.alice in [:running, {:ok, [:down, :tick]}]
  def tick_first(view), do: view.result.alice in [:running, {:ok, [:tick, :down]}]
  # who has been told to end says nothing more
  def end_last(view), do: view.result.alice != {:ok, [:told, :still]}
  # nobody hears of an end from somebody else first
  def down_before_word(view), do: view.result.alice != {:ok, [:word, :down]}
  # there is always an answer before the exit of the one who was asked
  def answer_first(view), do: view.result.alice != {:ok, [:exit, :answer]}
  def not_yet(view), do: view.result.alice != {:ok, {:told, 0}}
  def at_once(view), do: view.result.alice != {:ok, :none}
  def no_late(view), do: view.result.alice != {:ok, {:told, 1}}

  # ---- the programs

  defp two do
    first = receive(do: (m -> what(m)))
    [first, receive(do: (m -> what(m)))]
  end

  defp what({:DOWN, _, _, _, _}), do: :down
  defp what({:EXIT, _, _}), do: :exit
  defp what({:timeout, _, m}), do: m
  defp what({:"$gen_cast", m}), do: m
  defp what({:tag, m}), do: m
  defp what(m), do: m

  # a message, and one that goes by way of another process; `how` is what
  # the first is sent with
  def relay(how) do
    me = self()
    if how == :name, do: Process.register(me, :alice221)
    relay = spawn(fn -> receive(do: (m -> send(me, m))) end)

    spawn(fn ->
      case how do
        :send -> send(me, :direct)
        :name -> Process.send(:alice221, :direct, [])
        :cast -> GenServer.cast(me, :direct)
        :reply -> GenServer.reply({me, :tag}, :direct)
      end

      send(relay, :relayed)
    end)

    two()
  end

  # a worker that ends, and a timer
  def timer_down do
    :erlang.start_timer(1500, self(), :tick)
    {_, _} = spawn_monitor(fn -> :ok end)
    two()
  end

  # bob is told to end, alice is told so, and bob had something to say
  def told_to_end do
    me = self()

    bob =
      spawn(fn ->
        send(me, :still)
        receive(do: (:never -> :ok))
      end)

    spawn(fn ->
      Process.exit(bob, :enough)
      send(me, :told)
    end)

    two()
  end

  # two processes watch a third: one tells the other of its end
  def second_hand do
    me = self()
    bob = spawn(fn -> receive(do: (:go -> :ok)) end)
    Process.monitor(bob)

    spawn(fn ->
      Process.monitor(bob)
      send(bob, :go)
      receive(do: ({:DOWN, _, _, _, _} -> send(me, :word)))
    end)

    two()
  end

  # an answer, and the exit signal of another process that ends because of it
  def answer_exit do
    Process.flag(:trap_exit, true)
    me = self()
    other = spawn_link(fn -> receive(do: (:go -> :ok)) end)

    spawn(fn ->
      send(me, :answer)
      send(other, :go)
    end)

    two()
  end

  # a server answers with what its callback returns, and then ends a worker
  def server do
    worker = spawn(fn -> receive(do: (:go -> :ok)) end)
    ref = Process.monitor(worker)
    {:ok, server} = GenServer.start(Fix.Replay221.Server, worker)
    answer = GenServer.call(server, :end_worker)

    receive do
      {:DOWN, ^ref, _, _, _} -> {answer, 1}
    after
      0 -> {answer, 0}
    end
  end

  # a monitor of a process that has ended, and a look into the mailbox
  def nobody do
    {bob, ref} = spawn_monitor(fn -> :ok end)
    receive(do: ({:DOWN, ^ref, _, _, _} -> :ok))
    Process.monitor(bob)

    receive do
      m -> what(m)
    after
      0 -> :none
    end
  end

  # two messages of one process, and then the end of it
  def one_sender do
    me = self()

    spawn_monitor(fn ->
      send(me, :direct)
      send(me, :relayed)
    end)

    [first, second] = two()
    receive(do: ({:DOWN, _, _, _, _} -> [second, first]))
  end
end

defmodule Fix.Replay221.Server do
  @moduledoc false
  use GenServer
  def init(worker), do: {:ok, worker}
  def handle_call(:end_worker, _, worker), do: {:reply, :told, worker, {:continue, :end}}

  def handle_continue(:end, worker) do
    send(worker, :go)
    {:noreply, worker}
  end
end
