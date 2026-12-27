# Programs for `Laws.answered/1` request by request
# (test/step203_answered_test.exs).
defmodule Fix.Answered203 do
  defmodule Server do
    @moduledoc "What it does with a call is the request."
    use GenServer

    @impl true
    def init(_), do: {:ok, nil}

    @impl true
    def handle_call(:answer, _from, held), do: {:reply, :yes, held}
    def handle_call(:drop, _from, held), do: {:noreply, held}
    def handle_call(:hold, from, _held), do: {:noreply, from}
    def handle_call(:stop, _from, held), do: {:stop, :normal, held}
    # the link to the caller's node goes, and no answer comes
    def handle_call(:cut, {pid, _}, held) do
      Node.disconnect(node(pid))
      {:noreply, held}
    end

    # the answer is sent by another process
    def handle_call({:pass_to, pid}, from, held) do
      send(pid, {:answer, from})
      {:noreply, held}
    end

    # answers the call that is held, twice, and not this one
    def handle_call(:release, _from, nil), do: {:reply, :nothing_held, nil}

    def handle_call(:release, _from, held) do
      GenServer.reply(held, :yes)
      GenServer.reply(held, :yes)
      {:noreply, nil}
    end

    # answered behind what is in the mailbox now
    def handle_call(:answer_last, from, held) do
      send(self(), {:answer, from})
      {:noreply, held}
    end

    # answered in a step of its own
    def handle_call(:answer_after, from, held), do: {:noreply, held, {:continue, from}}

    @impl true
    def handle_continue(from, held) do
      GenServer.reply(from, :yes)
      {:noreply, held}
    end

    @impl true
    def handle_info({:answer, from}, held) do
      GenServer.reply(from, :yes)
      {:noreply, held}
    end
  end

  defmodule Machine do
    @moduledoc "Answers a call of the state :closed when it is open."
    @behaviour :gen_statem

    @impl true
    def callback_mode, do: :handle_event_function

    @impl true
    def init(_), do: {:ok, :closed, nil}

    @impl true
    def handle_event({:call, _from}, :enter, :closed, _), do: {:keep_state_and_data, [:postpone]}

    def handle_event({:call, from}, :enter, :open, _),
      do: {:keep_state_and_data, [{:reply, from, :yes}]}

    def handle_event(:cast, :open, _state, _), do: {:next_state, :open, nil}
  end

  # One call after the other. Each request is given its timeout.
  def calls(_server, []), do: []

  def calls(server, [{request, timeout} | rest]) do
    answer =
      try do
        GenServer.call(server, request, timeout)
      catch
        :exit, {reason, _} -> reason
      end

    [answer | calls(server, rest)]
  end

  # Answers one call for a server.
  def helper do
    receive do
      {:answer, from} -> GenServer.reply(from, :yes)
    end
  end

  def enter(machine), do: :gen_statem.call(machine, :enter)
  def open(machine), do: :gen_statem.cast(machine, :open)

  # Never ends, so that a call without an answer is no deadlock.
  def ticker do
    receive do
      :never -> :ok
    after
      10 -> ticker()
    end
  end
end
