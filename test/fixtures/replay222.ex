defmodule Fix.Replay222 do
  @moduledoc false
  # Programs for what step 222 changed in the replay of async_signals: :all: a
  # verdict of its own for a run with delayed messages, messages to an alias, a
  # gen_statem, a signal that is on its way when the trace ends, and a monitor
  # that arrives after both have ended.

  def never(view, bad), do: view.result.alice != {:ok, bad}
  # bob has done his part, and alice has not ended (nobody looks at a mailbox)
  def not_before(view), do: not (view.result.bob == {:ok, :done} and view.alive.alice)

  # ... and alice does not have what it caused (that is her mailbox)
  def not_unheard(view),
    do: not (view.result.bob == {:ok, :done} and view.alive.alice and view.messages.alice == [])

  defp look do
    receive do
      m -> what(m)
    after
      0 -> :none
    end
  end

  defp wait, do: receive(do: (m -> what(m)))

  defp what({:DOWN, _, _, _, _}), do: :down
  defp what(m), do: m

  # two senders, in either order
  def race do
    me = self()
    spawn(fn -> send(me, :one) end)
    spawn(fn -> send(me, :two) end)
    [wait(), wait()]
  end

  # a row of a table says that the message has been sent, and it is not there
  def row do
    me = self()
    t = :ets.new(:t222, [:public])

    spawn(fn ->
      send(me, :m)
      :ets.insert(t, {:sent, true})
    end)

    case :ets.lookup(t, :sent) do
      [_] -> {:sent, look()}
      [] -> :not_sent
    end
  end

  # a message to an alias, and one that goes by way of another process. `off`:
  # the alias is taken away before the first can have come
  def by_alias(how, off) do
    me = self()

    to =
      if how == :monitor,
        do:
          Process.monitor(spawn(fn -> receive(do: (:never -> :ok)) end), alias: :explicit_unalias),
        else: Process.alias()

    relay = spawn(fn -> receive(do: (m -> send(me, m))) end)

    spawn(fn ->
      if how == :options, do: Process.send(to, :direct, []), else: send(to, :direct)
      send(relay, :relayed)
    end)

    first = wait()
    if off, do: Process.unalias(to)
    [first, if(off, do: look(), else: wait())]
  end

  # two messages of one process, overtaken by a third that goes by way of
  # another one; and then the end of the first
  def one_sender do
    me = self()
    relay = spawn(fn -> receive(do: (m -> send(me, m))) end)

    spawn_monitor(fn ->
      send(me, :first)
      send(me, :second)
      send(relay, :relayed)
    end)

    [wait(), wait(), wait(), wait()]
  end

  # A worker that says its word and ends. Nobody waits for the end, but the
  # name is gone with it: {true, nil} says that it was there when its word had
  # come, and has ended since.
  def helper do
    me = self()

    helper =
      spawn(fn ->
        Process.register(self(), :helper222)
        send(me, :word)
      end)

    Process.monitor(helper)
    receive(do: (:word -> :ok))
    there = Process.whereis(:helper222) != nil
    {there, Process.whereis(:helper222)}
  end

  # ... and a look behind that: on a real node the DOWN is there
  def helper_look, do: {helper(), look()}

  # ---- a signal that is on its way when the trace ends

  def sleeper, do: receive(do: (:never -> :ok))

  # (bob goes on when alice is ready)
  def trapper(bob) do
    Process.flag(:trap_exit, true)
    send(bob, :ready)
    sleeper()
  end

  def watcher(bob) do
    Process.monitor(bob)
    send(bob, :ready)
    sleeper()
  end

  def exit_to(alice) do
    :ready = wait()
    Process.exit(alice, :enough)
    :done
  end

  def ends(_alice) do
    :ready = wait()
    :done
  end

  def tell(alice) do
    send(alice, :hello)
    :done
  end

  # ---- a gen_statem

  # someone switches the lamp on, and says so
  def lamp(lamp) do
    me = self()

    spawn(fn ->
      :gen_statem.cast(lamp, :on)
      send(me, :told)
    end)

    :told = wait()
    :gen_statem.call(lamp, :get)
  end

  def lamp_call(lamp), do: :gen_statem.call(lamp, :get)
  def lamp_on(lamp), do: :gen_statem.cast(lamp, :on)
end

defmodule Fix.Replay222.Lamp do
  @moduledoc false
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(:timed), do: {:ok, :off, 0, [{:state_timeout, 50, :late}]}
  def init(_), do: {:ok, :off, 0}
  def handle_event(:cast, :on, _, n), do: {:next_state, :on, n + 1}
  def handle_event(:state_timeout, :late, _, n), do: {:next_state, :dark, n}
  def handle_event({:call, from}, :get, s, _n), do: {:keep_state_and_data, [{:reply, from, s}]}
end
