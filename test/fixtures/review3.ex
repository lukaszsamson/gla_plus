# Cases from the third review round.

defmodule Fix.R3 do
  # Either finishes at once, or waits for a timer and then crashes.
  def maybe_wait do
    if GlaPlus.Model.choose([true, false]) do
      :ok
    else
      Process.send_after(self(), :tick, 10)

      receive do
        :tick -> exit(:boom)
      end
    end
  end

  # Waits for a message nobody sends, while a server keeps a timer going.
  def wait_forever(srv) do
    GenServer.call(srv, :start)

    receive do
      :never -> :ok
    end
  end

  def start_ticker(srv), do: GenServer.call(srv, :start)

  # The usual way to await several replies.
  def gather(srv) do
    refs =
      Enum.map([1, 2], fn n ->
        ref = make_ref()
        send(srv, {:echo, self(), ref, n})
        ref
      end)

    Enum.map(refs, fn ref ->
      receive do
        {^ref, v} -> v
      end
    end)
  end

  # monitors the other client and reports how it ended
  def watch(other) do
    ref = Process.monitor(other)

    receive do
      {:DOWN, ^ref, :process, _, reason} -> reason
    end
  end

  def quick, do: :done

  def owner_of_table do
    :ets.new(:r3_tab, [:named_table, :public])
    :made
  end

  def get(sm), do: :gen_statem.call(sm, :get)
  def off(sm), do: :gen_statem.cast(sm, :off)
  def enter(sm), do: :gen_statem.call(sm, :enter)
  def open(sm), do: :gen_statem.call(sm, :open)

  # after its own reply, tells the other waiting client; that one reports
  # which of the two messages it had first
  def enter_and_tell(sm, other) do
    r = :gen_statem.call(sm, :enter)
    send(other, :told)
    r
  end

  def enter_and_listen(sm) do
    ref = make_ref()
    send(sm, {:enter_async, self(), ref})

    receive do
      :told -> :told_first
      {^ref, _} -> :reply_first
    end
  end
end

defmodule Fix.R3.Ticker do
  use GenServer
  def init(_), do: {:ok, 0}

  def handle_call(:start, _from, n) do
    Process.send_after(self(), :tick, 100)
    {:reply, :ok, n}
  end

  def handle_info(:tick, n) do
    Process.send_after(self(), :tick, 100)
    {:noreply, n + 1}
  end

  def handle_info({:echo, pid, ref, v}, n) do
    send(pid, {ref, v})
    {:noreply, n}
  end
end

# Two zero state timeouts in one action list: only the last one counts.
defmodule Fix.R3.Zero do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function

  def init(kind) do
    actions =
      case kind do
        :state -> [{:state_timeout, 0, :old}, {:state_timeout, 0, :new}]
        :named -> [{{:timeout, :t}, 0, :old}, {{:timeout, :t}, 0, :new}]
        :positive -> [{:state_timeout, 50, :old}, {:state_timeout, 50, :new}]
        :cancelled -> [{:state_timeout, 0, :old}, {:state_timeout, :infinity, :new}]
      end

    {:ok, :waiting, [], actions}
  end

  def handle_event(_timeout, :old, _state, _data), do: exit(:superseded_timeout_fired)
  def handle_event(_timeout, :new, _state, data), do: {:next_state, :done, [:new | data]}

  def handle_event({:call, from}, :get, state, data),
    do: {:keep_state_and_data, [{:reply, from, {state, data}}]}
end

# A state timeout that fires while a message is queued must not be
# delivered once that message has changed the state.
defmodule Fix.R3.Lamp do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(_), do: {:ok, :on, [], [{:state_timeout, 1000, :too_long}]}

  def handle_event(:cast, :off, :on, data), do: {:next_state, :off, data}
  def handle_event(:cast, :off, :off, _data), do: :keep_state_and_data
  def handle_event(:state_timeout, :too_long, :on, data), do: {:next_state, :off, [:auto | data]}
  def handle_event(:state_timeout, _, :off, _data), do: exit(:stale_timeout_delivered)

  def handle_event({:call, from}, :get, state, data),
    do: {:keep_state_and_data, [{:reply, from, {state, data}}]}
end

# Answers every waiting caller when it opens.
defmodule Fix.R3.Gate do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(_), do: {:ok, :closed, []}

  def handle_event({:call, from}, :enter, :closed, waiting),
    do: {:keep_state, waiting ++ [from]}

  def handle_event(:info, {:enter_async, pid, ref}, :closed, waiting),
    do: {:keep_state, waiting ++ [{pid, ref}]}

  def handle_event({:call, from}, :enter, :open, _),
    do: {:keep_state_and_data, [{:reply, from, :entered}]}

  def handle_event(:info, {:enter_async, pid, ref}, :open, _),
    do: {:keep_state_and_data, [{:reply, {pid, ref}, :entered}]}

  def handle_event({:call, from}, :open, :closed, waiting) do
    replies = for w <- waiting, do: {:reply, w, :entered}
    {:next_state, :open, [], replies ++ [{:reply, from, :ok}]}
  end
end
