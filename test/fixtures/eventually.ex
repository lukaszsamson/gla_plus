# Programs for `eventually:` (test/step192_eventually_test.exs): servers
# that answer, stop, or put a request back for ever, and processes that go
# round for ever beside them.
defmodule Fix.Eventually do
  defmodule Server do
    @moduledoc "What it does with a request is its argument."
    use GenServer

    @impl true
    def init(:waits) do
      Process.send_after(self(), :wake, 5)
      {:ok, :waits}
    end

    def init(:continues), do: {:ok, :continues, {:continue, :again}}
    def init(mode), do: {:ok, mode}

    @impl true
    def handle_continue(:again, state), do: {:noreply, state, {:continue, :again}}

    @impl true
    def handle_call(:ask, _from, :answers), do: {:reply, :yes, :answers}
    def handle_call(:ask, _from, :stops), do: {:stop, :normal, :stops}
    def handle_call(:ask, _from, :forgets), do: {:noreply, :forgets}

    @impl true
    def handle_cast(:tick, state), do: {:noreply, state}

    # (the job goes to the end of its own queue)
    def handle_cast({:job, from}, :puts_back) do
      GenServer.cast(self(), {:job, from})
      {:noreply, :puts_back}
    end

    @impl true
    def handle_info(:wake, :waits), do: {:noreply, :woken}
  end

  defmodule Machine do
    @moduledoc "Makes itself the next event, for ever."
    @behaviour :gen_statem

    @impl true
    def callback_mode, do: :handle_event_function

    @impl true
    def init(_), do: {:ok, :round, nil, [{:next_event, :internal, :again}]}

    @impl true
    def handle_event(:internal, :again, :round, _data),
      do: {:keep_state_and_data, [{:next_event, :internal, :again}]}
  end

  def ask(server) do
    GenServer.call(server, :ask, :infinity)
  catch
    :exit, _ -> :no_answer
  end

  def ask_in_time(server) do
    GenServer.call(server, :ask, 5)
  catch
    :exit, _ -> :no_answer
  end

  def job(server) do
    GenServer.cast(server, {:job, self()})
    receive do: (:done -> :done)
  end

  def flood(server) do
    for _ <- 1..6, do: GenServer.cast(server, :tick)
    :ok
  end

  def idle, do: :ok

  # Never ends, and has no timer of the scenario's budget.
  def ticker do
    receive do
      :never -> :ok
    after
      10 -> ticker()
    end
  end

  # Goes round in one state.
  def spinner do
    Process.whereis(:nobody)
    spinner()
  end

  # Two processes that turn a bit of a shared table over for ever. Each
  # turn is one step, leaves the process where it was, and leads to the
  # state that the other's turn leads to.
  def two_turners do
    table = :ets.new(:bits, [:public])
    :ets.insert(table, {:bit, 0})
    spawn(fn -> turner(table) end)
    spawn(fn -> turner(table) end)
    :ok
  end

  def turner(table) do
    :ets.update_counter(table, :bit, {2, 1, 1, 0})
    turner(table)
  end

  # Two nodes that talk for ever, and one message beside that.
  def ping(other) do
    send(other, :ping)
    receive do: (:pong -> ping(other))
  end

  def pong(other) do
    receive do: (:ping -> send(other, :pong))
    pong(other)
  end

  def tell(other) do
    send(other, :news)
    :told
  end

  def hear, do: receive(do: (:news -> :heard))

  # A cut, at once or when it is told to.
  def cut(other) do
    Node.disconnect(node(other))
    :cut
  end

  def cut_when_told(other) do
    receive do: (:news -> cut(other))
  end

  def stop_node(name), do: GlaPlus.Node.stop(name)

  # The predicates.
  def answered(view, names), do: Enum.all?(names, &(view.result[&1] == {:ok, :yes}))
  def done(view, names), do: Enum.all?(names, &match?({:ok, _}, view.result[&1]))
  def woken(view), do: view.state.server == :woken
  def always(view), do: is_map(view.result)
  def never(view), do: view.finished == :never
  def no_boolean(_view), do: :yes
end
