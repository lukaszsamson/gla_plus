# State machines whose returns are given to them, and the processes that
# talk to them.
#
# A plan is a map: {state, content} => reaction, {:enter, state} => reaction,
# :init => what init/1 returns after {:ok, :a, data} (actions) or
# {:raw, term}. No entry: :keep_state_and_data. A reaction is a term of
# react/3 below. In actions, {:reply, {:to, content}, value} answers the last
# call with that content.
defmodule GS.React do
  def init({owner, plan}) do
    if plan[:trap], do: Process.flag(:trap_exit, true)
    data = %{owner: owner, plan: plan, n: 0, froms: %{}}

    case plan[:init] do
      nil -> {:ok, :a, data}
      {:raw, term} -> term
      :raise -> raise "init"
      {:exit, reason} -> exit(reason)
      {:throw, actions} -> throw({:ok, :a, data, actions})
      {:nap, ms, actions} -> nap(ms) && {:ok, :a, data, actions}
      actions -> {:ok, :a, data, actions}
    end
  end

  def nap(ms) do
    receive do
      :never -> false
    after
      ms -> true
    end
  end

  def event(:enter, old, state, data) do
    if data.plan[:tell_enter], do: send(data.owner, {:ev, state, :enter, old})
    react(data.plan[{:enter, state}], state, data)
  end

  def event({:call, from}, content, state, data) do
    send(data.owner, {:ev, state, :call, content})
    react(data.plan[{state, content}], state, put_in(data.froms[content], from))
  end

  # (random.exs: a plan with a limit reacts so many times, and then no more)
  def event(type, content, state, %{plan: %{limit: limit}, n: n} = data) do
    send(data.owner, {:ev, state, type, content})

    if n < limit,
      do: react(data.plan[{state, content}], state, %{data | n: n + 1}),
      else: {:keep_state, data}
  end

  def event(type, content, state, data) do
    send(data.owner, {:ev, state, type, content})
    react(data.plan[{state, content}], state, data)
  end

  defp react(what, state, data) do
    case what do
      nil ->
        {:keep_state, data}

      {:keep, acts} ->
        {:keep_state, data, acts(acts, data)}

      {:keep_and_data, acts} ->
        {:keep_state_and_data, acts(acts, data)}

      {:next, next, acts} ->
        {:next_state, next, data, acts(acts, data)}

      {:next, next} ->
        {:next_state, next, data}

      {:repeat, acts} ->
        {:repeat_state, data, acts(acts, data)}

      {:repeat_and_data, acts} ->
        {:repeat_state_and_data, acts(acts, data)}

      # (counts in the data: n)
      {:count, next, acts} ->
        {:next_state, next, %{data | n: data.n + 1}, acts(acts, data)}

      {:recount, acts} ->
        {:repeat_state, %{data | n: data.n + 1}, acts(acts, data)}

      {:until, n, _, last} when data.n >= n ->
        react(last, state, data)

      {:until, _, again, _} ->
        react(again, state, data)

      :stop ->
        :stop

      {:stop, reason} ->
        {:stop, reason}

      {:stop_data, reason} ->
        {:stop, reason, %{data | n: data.n + 1}}

      {:bye, reason, acts} ->
        {:stop_and_reply, reason, acts(acts, data)}

      {:bye_data, r, acts} ->
        {:stop_and_reply, r, acts(acts, data), %{data | n: data.n + 1}}

      {:throw, reaction} ->
        throw(react(reaction, state, data))

      {:nap, ms, reaction} ->
        nap(ms) && react(reaction, state, data)

      # an answer with reply/2 or reply/1, in the middle of the callback
      {:tell, to, value, reaction} ->
        told(to, value, data) && react(reaction, state, data)

      {:cast, content, reaction} ->
        :gen_statem.cast(self(), content) && react(reaction, state, data)

      {:timer, ms, content} ->
        :erlang.start_timer(ms, self(), content) && {:keep_state, data}

      {:raw, term} ->
        term

      :raise ->
        raise "react"

      {:exit, reason} ->
        exit(reason)

      {:error, reason} ->
        :erlang.error(reason)
    end
  end

  defp told(to, value, data), do: :gen_statem.reply(data.froms[to], value) == :ok

  defp acts(acts, data) when is_list(acts), do: Enum.map(acts, &act(&1, data))
  defp acts(act, data), do: act(act, data)

  defp act({:reply, {:to, content}, value}, data), do: {:reply, data.froms[content], value}

  defp act({:next_event, {:call, {:to, content}}, new}, data),
    do: {:next_event, {:call, data.froms[content]}, new}

  defp act(other, _data), do: other

  def terminate(reason, state, data) do
    send(data.owner, {:end, GS.C.norm(reason), state, data.n})

    case data.plan[:terminate] do
      nil -> :ok
      :raise -> raise "terminate"
      {:exit, reason} -> exit(reason)
      {:throw, value} -> throw(value)
      {:nap, ms} -> nap(ms)
    end
  end
end

# handle_event_function; the same with state enter calls; without terminate/3
defmodule GS.H do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(arg), do: GS.React.init(arg)
  def handle_event(type, content, state, data), do: GS.React.event(type, content, state, data)
  def terminate(reason, state, data), do: GS.React.terminate(reason, state, data)
end

defmodule GS.HE do
  @behaviour :gen_statem
  def callback_mode, do: [:handle_event_function, :state_enter]
  def init(arg), do: GS.React.init(arg)
  def handle_event(type, content, state, data), do: GS.React.event(type, content, state, data)
  def terminate(reason, state, data), do: GS.React.terminate(reason, state, data)
end

defmodule GS.HN do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(arg), do: GS.React.init(arg)
  def handle_event(type, content, state, data), do: GS.React.event(type, content, state, data)
end

# state_functions, without and with state enter calls
defmodule GS.S do
  @behaviour :gen_statem
  def callback_mode, do: :state_functions
  def init(arg), do: GS.React.init(arg)
  def a(type, content, data), do: GS.React.event(type, content, :a, data)
  def b(type, content, data), do: GS.React.event(type, content, :b, data)
  def c(type, content, data), do: GS.React.event(type, content, :c, data)
  def terminate(reason, state, data), do: GS.React.terminate(reason, state, data)
end

defmodule GS.SE do
  @behaviour :gen_statem
  def callback_mode, do: [:state_functions, :state_enter]
  def init(arg), do: GS.React.init(arg)
  def a(type, content, data), do: GS.React.event(type, content, :a, data)
  def b(type, content, data), do: GS.React.event(type, content, :b, data)
  def c(type, content, data), do: GS.React.event(type, content, :c, data)
  def terminate(reason, state, data), do: GS.React.terminate(reason, state, data)
end

defmodule GS.C do
  import GS.Jitter, only: [pause: 0]

  # Starts a machine, does the steps, and collects what the machine and the
  # helpers told, until nothing has come for `idle` ms.
  def run(module, plan, steps, idle, link) do
    Process.flag(:trap_exit, true)

    case started(module, {self(), plan}, link) do
      {:ok, pid} ->
        # (the link tells its end, or else a monitor)
        ref = if link, do: nil, else: Process.monitor(pid)
        did = steps(steps, pid)
        apart(did, seen(pid, ref, idle))

      other ->
        {:not_started, norm(other), seen(nil, nil, idle)}
    end
  end

  # Several machines, one after the other (random.exs).
  def many(runs) do
    Process.flag(:trap_exit, true)

    for [module, plan, steps, idle, true] <- runs do
      {:ok, pid} = started(module, {self(), plan}, true)
      outcome = apart(steps(steps, pid), seen(pid, nil, idle))
      Process.exit(pid, :kill)

      receive do
        {:EXIT, ^pid, _} -> outcome
      end
    end
  end

  # (each module by its name: with a module in a variable the check translates
  # every server there is, OTP's supervisor among them)
  for module <- [GS.H, GS.S, GS.HE, GS.SE, GS.HN] do
    defp started(unquote(module), arg, true), do: :gen_statem.start_link(unquote(module), arg, [])
    defp started(unquote(module), arg, false), do: :gen_statem.start(unquote(module), arg, [])
  end

  # What the machine told in one list, what the helpers told in another: who
  # of them comes first says nothing about the machine.
  defp apart(did, seen) do
    {did, for({:machine, what} <- seen, do: what),
     Enum.sort(for {:helper, what} <- seen, do: what)}
  end

  defp steps([], _), do: []

  defp steps([step | rest], pid) do
    pause()

    case step(step, pid) do
      :quiet -> steps(rest, pid)
      value -> [value | steps(rest, pid)]
    end
  end

  # (what a step gives is in the outcome, unless it is :quiet)
  defp step({:cast, content}, pid), do: quiet(:gen_statem.cast(pid, content))
  defp step({:info, content}, pid), do: quiet(send(pid, content))
  defp step({:nap, ms}, _), do: quiet(GS.React.nap(ms))
  defp step({:call, content}, pid), do: caught(fn -> :gen_statem.call(pid, content) end)
  defp step({:call, content, t}, pid), do: caught(fn -> :gen_statem.call(pid, content, t) end)
  defp step(:stop, pid), do: caught(fn -> :gen_statem.stop(pid) end)
  defp step({:stop, reason, t}, pid), do: caught(fn -> :gen_statem.stop(pid, reason, t) end)
  defp step(:get_state, pid), do: state(caught(fn -> :sys.get_state(pid) end))
  defp step({:exit, reason}, pid), do: quiet(Process.exit(pid, reason))
  defp step(:unlink, pid), do: quiet(Process.unlink(pid))

  # a helper that does steps of its own and tells what they gave
  defp step({:spawn, name, steps}, pid) do
    me = self()
    quiet(spawn(fn -> send(me, {:helper, name, steps(steps, pid)}) end))
  end

  # a caller that is killed after ms
  defp step({:doomed_call, content, ms}, pid) do
    caller = spawn(fn -> :gen_statem.call(pid, content) end)
    GS.React.nap(ms)
    quiet(Process.exit(caller, :kill))
  end

  # a request with a tag of its own, as gen:call sends it
  defp step({:raw_call, tag, content}, pid),
    do: quiet(send(pid, {:"$gen_call", {self(), tag}, content}))

  # the exit of a process the machine is linked to, that is not its parent
  defp step({:linked_exit, reason}, pid) do
    quiet(
      spawn(fn ->
        Process.link(pid)
        exit(reason)
      end)
    )
  end

  defp quiet(_), do: :quiet

  defp state({:ok, {state, data}}), do: {:state, state, data.n}
  defp state(other), do: other

  defp caught(f) do
    {:ok, f.()}
  catch
    :exit, {reason, {module, fun, args}} -> {:exit, norm(reason), module, fun, tl(args)}
    kind, reason -> {kind, norm(reason)}
  end

  defp seen(pid, ref, idle) do
    receive do
      {:ev, state, type, content} ->
        [{:machine, {state, type, plain(content)}} | seen(pid, ref, idle)]

      {:end, _, _, _} = last ->
        [{:machine, last} | seen(pid, ref, idle)]

      {:EXIT, ^pid, reason} ->
        [{:machine, {:exit, norm(reason)}} | seen(pid, ref, idle)]

      {:DOWN, ^ref, _, _, reason} ->
        [{:machine, {:down, norm(reason)}} | seen(pid, ref, idle)]

      {:helper, name, gave} ->
        [{:helper, {name, gave}} | seen(pid, ref, idle)]

      {:EXIT, _, reason} ->
        [{:helper, {:other_exit, norm(reason)}} | seen(pid, ref, idle)]

      other ->
        [{:helper, norm(other)} | seen(pid, ref, idle)]
    after
      idle -> []
    end
  end

  # what is the same on the BEAM and in the model: no pids, references, traces
  def norm({reason, stack}) when is_list(stack), do: {:error, plain(reason)}
  def norm(reason), do: plain(reason)

  defp plain(%{__exception__: true, __struct__: name}), do: name
  defp plain(x) when is_pid(x), do: :pid
  defp plain(x) when is_reference(x), do: :ref
  defp plain(x) when is_function(x), do: :fun
  defp plain(x) when is_map(x), do: :map
  defp plain([h | t]), do: [plain(h) | plain(t)]
  defp plain({a}), do: {plain(a)}
  defp plain({a, b}), do: {plain(a), plain(b)}
  defp plain({a, b, c}), do: {plain(a), plain(b), plain(c)}
  defp plain({a, b, c, d}), do: {plain(a), plain(b), plain(c), plain(d)}
  defp plain(x), do: x
end

defmodule GS.P do
  def ends(view), do: view.result.c1
end
