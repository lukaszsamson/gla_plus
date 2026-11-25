# gen_statem: a door with a lock. state_functions mode.
defmodule Fix.Door do
  @behaviour :gen_statem

  def callback_mode, do: :state_functions

  def init(code), do: {:ok, :locked, %{code: code, opened: 0}}

  def locked({:call, from}, {:unlock, code}, %{code: code} = data),
    do: {:next_state, :open, %{data | opened: data.opened + 1}, [{:reply, from, :ok}]}

  def locked({:call, from}, {:unlock, _wrong}, _data),
    do: {:keep_state_and_data, [{:reply, from, {:error, :wrong_code}}]}

  # nobody can walk through a locked door: wait until it opens
  def locked({:call, _from}, :enter, _data), do: {:keep_state_and_data, :postpone}
  def locked(:cast, :lock, _data), do: :keep_state_and_data

  def locked({:call, from}, :status, data),
    do: {:keep_state, data, {:reply, from, {:locked, data.opened}}}

  def open({:call, from}, :enter, _data), do: {:keep_state_and_data, [{:reply, from, :entered}]}
  def open(:cast, :lock, data), do: {:next_state, :locked, data}

  def open({:call, from}, {:unlock, _}, _data),
    do: {:keep_state_and_data, [{:reply, from, :already_open}]}

  def open({:call, from}, :status, data),
    do: {:keep_state, data, {:reply, from, {:open, data.opened}}}
end

# handle_event_function mode, with timeouts and next_event.
defmodule Fix.Light do
  @behaviour :gen_statem

  def callback_mode, do: :handle_event_function

  def init(_), do: {:ok, :off, []}

  # switching on starts a state timeout that switches it off again
  def handle_event({:call, from}, :on, :off, log),
    do: {:next_state, :on, log ++ [:on], [{:reply, from, :ok}, {:state_timeout, 1000, :too_long}]}

  def handle_event(:state_timeout, :too_long, :on, log),
    do: {:next_state, :off, log ++ [:auto_off]}

  def handle_event({:call, from}, :off, :on, log),
    do: {:next_state, :off, log ++ [:off], [{:reply, from, :ok}]}

  def handle_event({:call, from}, :off, :off, _log),
    do: {:keep_state_and_data, [{:reply, from, :ok}]}

  # one event turned into two: the second is handled before any message
  def handle_event(:cast, :blink, state, log),
    do: {:keep_state, log ++ [{:blink, state}], [{:next_event, :internal, :blinked}]}

  def handle_event(:internal, :blinked, _state, log), do: {:keep_state, log ++ [:blinked]}

  # a zero timeout is an event at once
  def handle_event(:cast, :poke, _state, log),
    do: {:keep_state, log ++ [:poke], [{{:timeout, :echo}, 0, :poked}]}

  def handle_event({:timeout, :echo}, :poked, _state, log), do: {:keep_state, log ++ [:echo]}

  def handle_event({:call, from}, :log, state, log),
    do: {:keep_state_and_data, [{:reply, from, {state, log}}]}

  def handle_event(:info, msg, _state, log), do: {:keep_state, log ++ [{:info, msg}]}

  def handle_event({:call, from}, :stop, _state, log),
    do: {:stop_and_reply, :normal, [{:reply, from, :bye}], log}
end

defmodule Fix.StatemClient do
  def unlock_and_enter(door) do
    wrong = :gen_statem.call(door, {:unlock, 0})
    ok = :gen_statem.call(door, {:unlock, 42})
    {wrong, ok, :gen_statem.call(door, :enter), :gen_statem.call(door, :status)}
  end

  # blocks until somebody else unlocks the door
  def enter(door), do: :gen_statem.call(door, :enter)

  def unlock(door), do: :gen_statem.call(door, {:unlock, 42})

  def lock_race(door) do
    :ok = :gen_statem.call(door, {:unlock, 42})
    :gen_statem.cast(door, :lock)
    :gen_statem.call(door, :status)
  end

  def on_and_look(light) do
    :ok = :gen_statem.call(light, :on)
    :gen_statem.call(light, :log)
  end

  def blink(light) do
    :gen_statem.cast(light, :blink)
    send(light, :hello)
    :gen_statem.cast(light, :poke)
    :gen_statem.call(light, :log)
  end

  def stop(light) do
    bye = :gen_statem.call(light, :stop)
    {bye, Process.alive?(light)}
  end
end
