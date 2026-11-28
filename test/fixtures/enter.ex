# gen_statem state enter calls: the callback is called with :enter and the
# state it comes from, after init/1 and after every change of state.
defmodule Fix.Enter.Light do
  @behaviour :gen_statem

  def start_link(arg), do: :gen_statem.start_link(__MODULE__, arg, [])
  def callback_mode, do: [:state_functions, :state_enter]
  def init(_), do: {:ok, :red, []}

  def red(:enter, old, log), do: {:keep_state, [{old, :red} | log]}
  def red({:call, from}, :go, log), do: {:next_state, :green, log, [{:reply, from, :ok}]}
  def red({:call, from}, :stay, log), do: {:next_state, :red, log, [{:reply, from, :ok}]}

  def red({:call, from}, :log, log),
    do: {:keep_state_and_data, [{:reply, from, Enum.reverse(log)}]}

  # green goes back by itself: a state timeout of zero, asked for in the enter call
  def green(:enter, old, log),
    do: {:keep_state, [{old, :green} | log], [{:state_timeout, 0, :back}]}

  def green(:state_timeout, :back, log), do: {:next_state, :red, log}
  def green({:call, _from}, :log, _log), do: {:keep_state_and_data, [:postpone]}
end

defmodule Fix.Enter.One do
  @behaviour :gen_statem

  def start_link(arg), do: :gen_statem.start_link(__MODULE__, arg, [])
  def callback_mode, do: [:handle_event_function, :state_enter]
  def init(_), do: {:ok, :off, 0}

  def handle_event(:enter, _old, :on, n), do: {:keep_state, n + 1}
  def handle_event(:enter, _old, :off, _n), do: :keep_state_and_data

  def handle_event({:call, from}, :flip, :off, n),
    do: {:next_state, :on, n, [{:reply, from, :on}]}

  def handle_event({:call, from}, :flip, :on, n),
    do: {:next_state, :off, n, [{:reply, from, :off}]}

  def handle_event({:call, from}, :count, _state, n),
    do: {:keep_state_and_data, [{:reply, from, n}]}
end

# an enter call that tries to change the state: gen_statem ends the process
defmodule Fix.Enter.Bad do
  @behaviour :gen_statem

  def start_link(arg), do: :gen_statem.start_link(__MODULE__, arg, [])
  def callback_mode, do: [:handle_event_function, :state_enter]
  def init(_), do: {:ok, :a, 0}
  def handle_event(:enter, _old, :a, _n), do: :keep_state_and_data
  def handle_event(:enter, _old, :b, n), do: {:next_state, :c, n}
  def handle_event({:call, from}, :go, :a, n), do: {:next_state, :b, n, [{:reply, from, :ok}]}
end

defmodule Fix.Enter do
  def light do
    {:ok, l} = Fix.Enter.Light.start_link(nil)
    :ok = :gen_statem.call(l, :go)
    :ok = :gen_statem.call(l, :stay)
    :gen_statem.call(l, :log)
  end

  def one do
    {:ok, s} = Fix.Enter.One.start_link(nil)
    a = :gen_statem.call(s, :flip)
    b = :gen_statem.call(s, :flip)
    c = :gen_statem.call(s, :flip)
    {a, b, c, :gen_statem.call(s, :count)}
  end

  def bad do
    Process.flag(:trap_exit, true)
    {:ok, s} = Fix.Enter.Bad.start_link(nil)
    :ok = :gen_statem.call(s, :go)

    receive do
      # (on the BEAM the reason comes with a stacktrace)
      {:EXIT, ^s, {{tag, _return}, _stack}} -> tag
      {:EXIT, ^s, {tag, _return}} -> tag
    end
  end
end
