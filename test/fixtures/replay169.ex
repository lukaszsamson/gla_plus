defmodule Fix.Replay169 do
  def call(door) do
    :gen_statem.cast(door, :open)
    :gen_statem.call(door, :read)
  end

  def timer(mode) do
    ref = :erlang.start_timer(1000, self(), :hello)

    case mode do
      :cancel -> is_integer(:erlang.cancel_timer(ref))
      :wait -> receive do: ({:timeout, ^ref, :hello} -> true)
    end
  end

  def empty, do: GenServer.multi_call([], :bob, :question, 1000) == {[], []}
  def long, do: :erlang.start_timer(2001, self(), :hello) != nil

  def multi(peer) do
    {[], [site]} = GenServer.multi_call([node(peer)], :bob, :question, 1000)
    site == node(peer)
  end

  def idle, do: :ok
  def missed(view), do: view.result.alice != {:ok, true}

  def wrong(view), do: view.state.door != {:open, 2}
end

defmodule Fix.Replay169.Door do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(_), do: {:ok, :closed, 0}

  def handle_event(:cast, :open, :closed, 0),
    do: {:next_state, :open, 1, [{:next_event, :internal, :inc}]}

  def handle_event(:internal, :inc, :open, n), do: {:keep_state, n + 1}

  def handle_event({:call, from}, :read, :open, n),
    do: {:keep_state_and_data, [{:reply, from, n}]}
end

defmodule Fix.Replay169.States do
  @behaviour :gen_statem
  def callback_mode, do: :state_functions
  def init(_), do: {:ok, :closed, 0}
  def closed(:cast, :open, _), do: {:next_state, :open, 2}

  def open({:call, from}, :read, n) do
    :gen_statem.reply(from, n)
    :keep_state_and_data
  end
end
