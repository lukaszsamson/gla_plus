# A gen_statem started during the run: by its own start_link, by name,
# and as the child of a supervisor.
defmodule Fix.DynSm.Door do
  @behaviour :gen_statem

  def start_link(arg), do: :gen_statem.start_link(__MODULE__, arg, [])

  def child_spec(arg),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [arg]}, restart: :permanent}

  def callback_mode, do: :handle_event_function

  def init(:refuse), do: :ignore
  def init(:fail), do: {:stop, :failed}
  def init(n), do: {:ok, :closed, n}

  def handle_event({:call, from}, :open, :closed, n),
    do: {:next_state, :open, n + 1, [{:reply, from, :opened}]}

  def handle_event({:call, from}, :open, :open, _n),
    do: {:keep_state_and_data, [{:reply, from, :already}]}

  def handle_event({:call, from}, :count, _state, n),
    do: {:keep_state_and_data, [{:reply, from, n}]}

  def handle_event(:cast, :crash, _state, _n), do: exit(:crashed)
  def handle_event(:info, _msg, _state, _n), do: :keep_state_and_data
end

defmodule Fix.DynSm do
  alias Fix.DynSm.Door

  def start do
    {:ok, d} = Door.start_link(0)
    {:gen_statem.call(d, :open), :gen_statem.call(d, :open), :gen_statem.call(d, :count)}
  end

  def named do
    {:ok, d} = :gen_statem.start_link({:local, :door}, Door, 5, [])
    again = :gen_statem.start_link({:local, :door}, Door, 6, [])

    {:gen_statem.call(:door, :open), :gen_statem.call(:door, :count),
     again == {:error, {:already_started, d}}}
  end

  def refused do
    Process.flag(:trap_exit, true)
    {Door.start_link(:refuse), Door.start_link(:fail)}
  end

  # a supervisor's child: it crashes and is started again, in its first state
  def supervised do
    {:ok, sup} = Supervisor.start_link([{Door, 0}], strategy: :one_for_one)
    [{_, d, _, _}] = Supervisor.which_children(sup)
    :opened = :gen_statem.call(d, :open)
    ref = Process.monitor(d)
    :gen_statem.cast(d, :crash)

    receive do
      {:DOWN, ^ref, _, _, reason} ->
        [{_, d2, _, _}] = Supervisor.which_children(sup)
        {reason, d2 != d, :gen_statem.call(d2, :count), :gen_statem.call(d2, :open)}
    end
  end

  def stop do
    {:ok, d} = Door.start_link(0)
    ref = Process.monitor(d)
    r = :gen_statem.stop(d)

    receive do
      {:DOWN, ^ref, _, _, reason} -> {r, reason}
    end
  end

  # the supervisor goes down: its gen_statem child goes with it
  def sup_stop do
    {:ok, sup} = Supervisor.start_link([{Door, 0}], strategy: :one_for_one)
    [{_, d, _, _}] = Supervisor.which_children(sup)
    ref = Process.monitor(d)
    :ok = Supervisor.stop(sup)

    receive do
      {:DOWN, ^ref, _, _, reason} -> reason
    end
  end
end
