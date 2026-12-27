# A state machine whose reactions are given to it. It tells its owner what
# its callback sees, with the count in its data, and what terminate/3 is
# given. Nothing here has the atom that updates a timeout, but as data.
defmodule Fix.Statem202.Machine do
  @behaviour :gen_statem

  def callback_mode, do: [:handle_event_function, :state_enter]
  def init({owner, tag, plan}), do: {:ok, :a, {{owner, tag}, plan, 0}, plan[:init] || []}

  def handle_event(:enter, old, state, {to, plan, n} = data) do
    if plan[:tell_enter], do: tell(to, {:enter, old, state, n})
    react(plan[{:enter, state}] || {:keep, []}, data)
  end

  def handle_event(type, content, state, {to, plan, n} = data) do
    tell(to, {state, type, content, n})
    react(plan[{state, content}] || {:keep, []}, data)
  end

  def terminate(reason, state, {to, _, n}), do: tell(to, {:terminate, short(reason), state, n})

  defp react(reaction, {to, plan, n} = data) do
    case reaction do
      {:keep, acts} -> {:keep_state_and_data, acts}
      {:count, acts} -> {:keep_state, {to, plan, n + 1}, acts}
      {:next, state, acts} -> {:next_state, state, {to, plan, n + 1}, acts}
      {:repeat, acts} -> {:repeat_state, {to, plan, n + 1}, acts}
      {:repeat_same, []} -> :repeat_state_and_data
      {:repeat_same, acts} -> {:repeat_state_and_data, acts}
      {:until, m, first, _} when n < m -> react(first, data)
      {:until, _, _, second} -> react(second, data)
      {:sleep, ms, reaction} -> react_after(ms, reaction, data)
      {:stop, reason} -> {:stop, reason}
      {:give, value} -> value
      {:exit, reason} -> exit(reason)
      :raise -> raise ArgumentError
    end
  end

  defp react_after(ms, reaction, data) do
    Process.sleep(ms)
    react(reaction, data)
  end

  defp tell({owner, tag}, what), do: send(owner, {tag, what})

  defp short({reason, what}) when is_atom(reason), do: {reason, what}
  defp short(%{__struct__: name}), do: name
  defp short(reason), do: reason
end

defmodule Fix.Statem202.Events do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(owner), do: {:ok, :a, owner}

  def handle_event(type, content, :a, owner) do
    send(owner, {:event, type, content})
    :keep_state_and_data
  end
end

defmodule Fix.Statem202.Server do
  use GenServer
  def init(owner), do: {:ok, owner}

  def handle_call(what, from, owner) do
    send(owner, {:call, what, from})

    case what do
      :noreply -> {:noreply, owner}
      :continue -> {:noreply, owner, {:continue, :more}}
      :stop -> {:stop, :shutdown, owner}
      :bad -> :nonsense
      :exit -> exit(:shutdown)
      :reply -> {:reply, :ok, owner}
      :stop_reply -> {:stop, :shutdown, :ok, owner}
    end
  end

  def handle_continue(what, owner), do: {:noreply, tap(owner, &send(&1, {:continue, what}))}
  def handle_info(what, owner), do: {:noreply, tap(owner, &send(&1, {:info, what}))}
  def terminate(reason, owner), do: send(owner, {:terminate, reason})
end

defmodule Fix.Statem202 do
  alias Fix.Statem202.{Events, Machine, Server}

  # Programs {plan, steps, how many things the machine tells}, one after the
  # other: what it told.
  def machines(programs) do
    Process.flag(:trap_exit, true)
    Enum.map(programs, fn {plan, steps, n} -> machine(plan, steps, n) end)
  end

  defp machine(plan, steps, n) do
    tag = make_ref()
    {:ok, pid} = :gen_statem.start_link(Machine, {self(), tag, plan}, [])
    Enum.each(steps, &step(pid, &1))
    told = for _ <- 1..n, do: told(tag)
    Process.exit(pid, :kill)
    receive(do: ({:EXIT, ^pid, _} -> :ok))
    told ++ rest(tag)
  end

  defp step(_, {:nap, ms}), do: Process.sleep(ms)
  defp step(pid, content), do: :gen_statem.cast(pid, content)
  defp told(tag), do: receive(do: ({^tag, what} -> what))
  defp rest(tag), do: receive(do: ({^tag, what} -> [{:too_much, what}]), after: (0 -> []))

  # A state enter call that is repeated for ever.
  def endless(acts) do
    {:ok, _} =
      :gen_statem.start_link(
        Machine,
        {self(), 1, %{{:enter, :b} => {:repeat_same, acts}, {:a, :go} => {:next, :b, []}}},
        []
      )
      |> tap(fn {:ok, pid} -> :gen_statem.cast(pid, :go) end)

    receive(do: ({1, what} -> what))
  end

  # '$gen_call' messages written by hand, with whatever From
  def odd_statem(froms) do
    {:ok, pid} = :gen_statem.start_link(Events, self(), [])

    for from <- froms do
      send(pid, {:"$gen_call", from, :hello})
      receive(do: ({:event, type, content} -> {type, content}))
    end
  end

  def odd_server(froms, what, n) do
    Process.flag(:trap_exit, true)

    for from <- froms do
      {:ok, pid} = GenServer.start_link(Server, self())
      send(pid, {:"$gen_call", from, what})
      send(pid, :after)
      for _ <- 1..n, do: next(pid)
    end
  end

  defp next(pid) do
    receive do
      {:EXIT, ^pid, reason} -> {:exit, reason}
      {_, _} = told -> told
      {:call, _, _} = told -> told
    end
  end
end
