# Programs for `leads_to:` and `Laws.answered/1`
# (test/step198_leads_to_test.exs).
defmodule Fix.LeadsTo do
  defmodule Desk do
    @moduledoc "Takes requests as casts and notes what was asked and what was answered."
    use GenServer

    @impl true
    def init(mode), do: {:ok, %{mode: mode, asked: [], answered: []}}

    @impl true
    def handle_cast({:ask, id}, state) do
      state = %{state | asked: [id | state.asked]}

      case state.mode do
        :drops_second when length(state.asked) == 2 ->
          {:noreply, state}

        :timer ->
          Process.send_after(self(), {:answer, id}, 5)
          {:noreply, state}

        _ ->
          {:noreply, state, {:continue, {:answer, id}}}
      end
    end

    # (the request goes to the end of its own queue)
    def handle_cast({:later, id}, state), do: {:noreply, state, {:continue, {:answer, id}}}

    @impl true
    def handle_continue({:answer, id}, %{mode: :defers} = state) do
      GenServer.cast(self(), {:later, id})
      {:noreply, state}
    end

    def handle_continue({:answer, id}, state), do: {:noreply, answer(state, id)}

    @impl true
    def handle_info({:answer, id}, state), do: {:noreply, answer(state, id)}

    defp answer(state, id), do: %{state | answered: [id | state.answered]}
  end

  defmodule Server do
    @moduledoc "What it does with a call is its argument."
    use GenServer

    @impl true
    def init(mode), do: {:ok, {mode, 0}}

    @impl true
    def handle_call(:ask, _from, {:answers, n}), do: {:reply, :yes, {:answers, n}}
    def handle_call(:ask, _from, {:drops_second, 1}), do: {:noreply, {:drops_second, 0}}
    def handle_call(:ask, _from, {:drops_second, 0}), do: {:reply, :yes, {:drops_second, 1}}
    def handle_call(:ask, _from, {:forgets, n}), do: {:noreply, {:forgets, n}}
    def handle_call(:ask, _from, {:stops, n}), do: {:stop, :normal, {:stops, n}}
    def handle_call(:ask, from, {:late, n}), do: {:noreply, {:late, n}, {:continue, from}}

    @impl true
    def handle_continue(from, state) do
      GenServer.reply(from, :yes)
      {:noreply, state}
    end
  end

  defmodule Machine do
    @moduledoc "Postpones every call, or stops at the first."
    @behaviour :gen_statem

    @impl true
    def callback_mode, do: :handle_event_function

    @impl true
    def init(mode), do: {:ok, mode, nil}

    @impl true
    def handle_event({:call, _from}, :ask, :postpones, _data),
      do: {:keep_state_and_data, [:postpone]}

    def handle_event({:call, _from}, :ask, :stops, _data), do: {:stop, :normal}

    def handle_event({:call, from}, :ask, :answers, _data),
      do: {:keep_state_and_data, [{:reply, from, :yes}]}
  end

  def post(server, ids) do
    for id <- ids, do: GenServer.cast(server, {:ask, id})
    :ok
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

  def ask_machine(server) do
    :gen_statem.call(server, :ask)
  catch
    :exit, _ -> :no_answer
  end

  def kill(pid) do
    Process.exit(pid, :kill)
    :ok
  end

  def cut(other) do
    Node.disconnect(node(other))
    :ok
  end

  def idle, do: :ok

  # Never ends, so that a call without an answer is no deadlock.
  def ticker do
    receive do
      :never -> :ok
    after
      10 -> ticker()
    end
  end

  # The predicates (the state is nil until init/1 has returned).
  def asked(view, id), do: id in desk(view).asked
  def answered(view, id), do: id in desk(view).answered
  def open(view), do: desk(view).asked != desk(view).answered
  def closed(view), do: not open(view)
  def always(view), do: is_map(view.result)
  def never(view), do: view.finished == :never

  defp desk(%{state: %{desk: nil}}), do: %{asked: [], answered: []}
  defp desk(view), do: view.state.desk
end
