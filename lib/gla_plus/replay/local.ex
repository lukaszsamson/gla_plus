defmodule GlaPlus.Replay.Local do
  @moduledoc """
  In which order the script of `GlaPlus.Replay` takes the steps of a
  counterexample found with `async_signals: :all`, on one node.

  In such a trace a message or a signal is sent in one step and arrives in
  a later one. Inside a node of the BEAM it is with its receiver when the
  sender goes on. Suspending the receiver until the step of the arrival
  changes nothing: what comes to a suspended process is queued in the order
  in which it comes, and a receiver that takes no step in between would not
  have looked. What makes a trace hard is a receiver that does go on, or that
  gets something else first. There are two ways to give it that:

    * **The script keeps the message** (`hold`). A `send`, a
      `GenServer.cast/2` or a `GenServer.reply/2` in the code of the program
      gives its message to the script, which sends it to the receiver at the
      step of the arrival. Nobody can tell: a message does not say who sent
      it. What this makes is a delay that the BEAM allows, because it
      promises an order for the signals of one sender to one receiver and
      no other; the script refuses to let a message overtake an earlier one
      of the same sender to the same receiver.

    * **The sender takes its step later.** All else cannot be kept without
      being seen: an exit signal and a `DOWN` have their sender's pid in them, a
      reply that a callback returns and a request of a call are sent by OTP's
      code. For these the script takes the step that sends them (the exit,
      the end of the process, the return of the callback, the call) as late as
      just before the arrival. That is another order of steps than the trace
      has, of which no process can see a difference, and it is a run of the
      real program with nothing kept or changed.

  `schedule/3` finds such an order, or says at which step there is none.
  A step has to come after another one if

    * both are of one process;
    * the one looks into a mailbox (or is an arrival in it) and the other is
      an arrival in the same mailbox. For a signal that is not kept that
      means: all that the receiver looked at or got before the arrival comes
      before the step that sends it;
    * a process would be ended by the signal: all its steps come before;
    * one is the end of a process, or a change of something shared (names, ETS
      tables, persistent terms, ...), and the other one can see it;
    * both are about time (a timer starts, fires, is cancelled; a receive
      gives up).

  If these cannot all hold, a signal that the script cannot keep arrives
  after something that is itself a consequence of it, and the trace gets no
  script. The BEAM may have such runs: the script has no means to force them.

  Of the steps that are left in their places, and of those that are not,
  the script compares what it always does (`GlaPlus.Replay.Nodes`), at the
  moment it takes them: the operation, the message, the mailbox. A schedule
  that is wrong ends with `COULD NOT REPLAY`.
  """

  import GlaPlus.Replay.Nodes, only: [cannot: 2, what: 1]
  alias GlaPlus.Replay.Nodes

  @type signal :: map()

  # How a turn begins or ends when the process looks into its mailbox, or
  # does something that depends on what has come.
  @looks ~w(recv receive resume down fardown timeout event started)
  @blind ~w(send cast reply call spawn start monitor link alias unalias make_ref unique_int
            ret receive alive whereis_a whereis_g register unregister ets choose
            pt_put pt_get pt_erase start_timer)

  # What touches nothing that another process can see but for its message.
  @own ~w(send cast reply call spawn monitor link alias unalias make_ref ret receive ends terminate
          flag exit unlink demonitor choose start_timer cancel_timer timed_out ack)
  @time ~w(start_timer cancel_timer timed_out)

  # Messages of the program's own code.
  @held ~w(send cast reply)

  @doc """
  The steps in the order in which the script takes them. `signals`: every
  signal of the trace (`GlaPlus.Replay.Nodes`); `last`: what is asked of
  the last state, `:law` for a function of the view, and whether a process
  is alive in it (`alive`) and traps exits (`trap`).
  """
  @spec schedule([map()], [signal()], map()) :: [map()]
  def schedule(steps, signals, last) do
    by_n = Map.new(steps, &{&1.n, &1})
    ends = for step <- steps, {p, _} <- step.died, into: %{}, do: {p, step.n}
    signals = signals |> Enum.sort_by(& &1.id) |> Enum.reduce(%{}, &caused(&1, &2, by_n, ends))
    all = Map.values(signals) |> Enum.sort_by(& &1.id)
    pairs!(all)
    all = Enum.map(all ++ untold(all, steps, ends), &fatal(&1, by_n))
    for e <- all, do: link!(e, by_n, ends)
    for e <- all, do: left!(e, last)
    arrivals = for %{gone: m, how: :arrived} = e <- all, into: %{}, do: {m, e}
    nodes = Enum.map(steps, &node(&1, arrivals))
    deps = deps(nodes, all, ends)

    order =
      case sort(Enum.map(nodes, & &1.n), deps) do
        {:ok, order} -> order
        :cycle -> refuse(all, deps, by_n, looks(nodes))
      end

    # (one that never arrives is kept, too, and not given to anybody)
    kept = for %{held: true} = e <- all, into: MapSet.new(), do: e.cause

    {steps, _} =
      Enum.map_reduce(order, 0, fn n, latest ->
        step = by_n[n] |> Map.delete(:meta)
        step = if n in kept, do: Map.put(step, :hold, true), else: step
        step = if n < latest and step.do != :nothing, do: Map.put(step, :moved, true), else: step
        {arrival(step, arrivals[n]), max(latest, n)}
      end)

    steps
  end

  defp arrival(step, nil), do: step
  defp arrival(step, %{held: true} = e), do: Map.merge(step, %{do: :release, sent: e.cause})
  defp arrival(step, e), do: Map.merge(step, %{do: :came, sent: e.cause, from: e.from, to: e.to})

  # The step in which a real node sends the signal, and whether the script
  # can keep it. (The model sends the news of a death in a step after it,
  # and the answer to a monitor of nobody when that arrives.)
  defp caused(e, signals, by_n, ends) do
    step = by_n[e.born]
    died = ends[e.from]

    # (the answer to a link or a monitor of a process that is not there)
    nobody = step.do == :turn and step.proc == e.to and e.from != e.to

    cause =
      cond do
        nobody -> e.born
        id = step.meta[:arrives] -> signals[id].cause
        e.kind in [:down, :farexit, :link] and died != nil and died <= e.born -> died
        true -> e.born
      end

    held = e.kind == :mail and step.do == :turn and step.op in @held and step.proc == e.from
    Map.put(signals, e.id, Map.merge(e, %{cause: cause, held: held, nobody: nobody}))
  end

  # Whom the end of a process tells on a real node, where the model has not
  # come to it: the trace ends, or the other one has ended first.
  defp untold(signals, steps, ends) do
    sent = for e <- signals, e.kind in [:down, :farexit, :link], do: {e.from, e.to, e.cause}

    for {step, i} <- Enum.with_index(steps),
        {p, {q, kind}} <- step.meta.tells,
        {_, reason} <- [List.keyfind(step.died, p, 0)],
        ends[q] == nil or ends[q] > step.n,
        {p, q, step.n} not in sent do
      %{
        id: {:untold, i, q, kind},
        from: p,
        to: q,
        kind: kind,
        address: nil,
        key: {nil, reason},
        born: step.n,
        cause: step.n,
        gone: ends[q] || :infinity,
        how: if(ends[q], do: :void),
        held: false,
        nobody: false
      }
    end
  end

  # whether a real process ends by it
  defp fatal(e, by_n) do
    reason =
      if e.kind in [:exit, :farexit, :link] do
        case e.key |> elem(1) |> reason() do
          {:EXIT, _, reason} -> reason
          reason -> reason
        end
      end

    # (as it is when the signal arrives: what makes it trap exits comes first)
    at = if e.how == :arrived, do: e.gone, else: e.cause
    traps = e.to in by_n[at].meta.traps

    fatal =
      e.kind in [:exit, :farexit, :link] and
        ((e.kind == :exit and reason == :kill) or (reason != :normal and not traps))

    Map.merge(e, %{fatal: fatal, idle: e.kind != :down and reason == :normal and not traps})
  end

  defp reason({:rec, %{"k" => "info", "msg" => message}}), do: Nodes.term(message)
  defp reason({:rec, _} = value), do: Nodes.term(value)
  defp reason(value), do: value

  # link/1 for a process that has ended raises, unless the caller traps
  # exits. The model has the request on its way, and the answer after it.
  defp link!(%{kind: :linkreq} = e, by_n, ends) do
    died = ends[e.to]

    if died != nil and died <= e.gone and (ends[e.from] || :infinity) > died and died > e.cause and
         e.from not in by_n[e.cause].meta.traps do
      cannot(
        e.cause,
        "#{e.from} calls link/1 for #{e.to}, which ends at step #{died} before it hears of that. On a real node link/1 has made the link by then, or finds nobody and raises"
      )
    end
  end

  defp link!(_e, _by_n, _ends), do: :ok

  # The model keeps the order of one sender to one receiver. A trace that
  # does not is none of the model's.
  defp pairs!(signals) do
    for %{how: :arrived} = later <- signals,
        first <- signals,
        first.id < later.id and first.from == later.from and first.to == later.to,
        first.how == nil or (first.how == :arrived and first.gone > later.gone) do
      cannot(
        later.gone,
        "#{what(later)} arrives before #{what(first)}, which was sent first (step #{first.cause}): the signals of one process to another arrive in the order in which they were sent"
      )
    end
  end

  # A signal that is still on its way in the last state is with its
  # receiver on a real node, unless the script keeps it.
  defp left!(%{how: nil, held: false} = e, last) do
    cond do
      e.idle ->
        :ok

      e.kind in [:monitor, :linkreq, :unlinkreq] or not last.alive.(e.to) ->
        :ok

      e.fatal ->
        cannot(
          e.cause,
          "#{what(e)} is still on its way when the trace ends. On a real node it has arrived, and has ended #{e.to}; the script cannot keep it"
        )

      last.law ->
        cannot(
          e.cause,
          "#{what(e)} is still on its way when the trace ends. On a real node it is in the mailbox of #{e.to}, which the property can look at; the script cannot keep it"
        )

      true ->
        :ok
    end
  end

  defp left!(_e, _last), do: :ok

  # ---- what has to come before what

  defp node(step, arrivals) do
    %{act: act, p: p} = step.meta
    turn = step.do == :turn or step.meta.turn
    op = if step.do == :turn, do: step.op
    e = arrivals[step.n]
    fires = step.do == :timer

    # whose mailbox it is about
    looks =
      cond do
        e != nil and e.kind in [:monitor, :linkreq, :unlinkreq] -> nil
        e != nil -> e.to
        fires or act == "late" -> p
        turn and (act in @looks or op == nil or op not in @blind) -> p
        true -> nil
      end

    %{
      n: step.n,
      proc: if(turn, do: p),
      looks: looks,
      world: (turn and op != nil and op not in @own) or step.meta.named or other?(step, turn, e),
      time: step.do in [:timer, :tick] or op in @time or act == "timeout",
      nobody: step.meta.nobody,
      told: step.meta.told,
      whom: step.meta.whom,
      linked: step.meta.linked
    }
  end

  # (a step of no process that is none of those above: left in its place)
  defp other?(step, turn, e),
    do: not turn and e == nil and step.do not in [:nothing, :timer, :tick]

  defp deps(nodes, signals, ends) do
    looks = looks(nodes)
    turns = Enum.group_by(nodes, & &1.proc, & &1.n)

    # (one that is ended by a signal has ended as soon as that is sent: what
    # comes before its end comes before that step)
    killed =
      for %{fatal: true, how: :arrived} = e <- signals,
          ends[e.to] == e.gone,
          into: %{},
          do: {e.gone, e}

    # what comes before the end of p in the trace, and after it
    around = fn m, p -> if m > ends[p], do: [{ends[p], m}], else: [{m, ends[p]}] end

    edges =
      chains(Map.delete(turns, nil)) ++
        chains(Map.delete(looks, nil)) ++
        chains(%{time: for(%{time: true, n: n} <- nodes, do: n)}) ++
        chains(%{world: for(%{world: true, n: n} <- nodes, do: n)}) ++
        for({p, n} <- ends, %{world: true, n: m} <- nodes, m != n, x <- around.(m, p), do: x) ++
        for(
          {p, n} <- ends,
          m <- Map.get(turns, p, []) ++ Map.get(looks, p, []),
          m != n,
          x <- around.(m, p),
          do: x
        ) ++
        for(%{nobody: true} = e <- signals, n = ends[e.from], do: {n, e.cause}) ++
        for(%{n: m, whom: all} <- nodes, q <- all, n = ends[q], n < m, do: {n, m}) ++
        for(
          {n, e} <- killed,
          %{n: m, linked: pairs} <- nodes,
          m == e.cause,
          {p, q} <- pairs,
          p == e.to and is_map_key(ends, q) and ends[q] in m..n//1,
          do: {ends[q], n}
        ) ++
        nobody(nodes) ++
        Enum.flat_map(signals, &signal(&1, looks, turns, ends, around))

    # %{step => the steps before it}
    for {a, b} <- Enum.flat_map(edges, &sooner(&1, killed)), a != b, reduce: %{} do
      deps -> Map.update(deps, b, MapSet.new([a]), &MapSet.put(&1, a))
    end
  end

  defp sooner({a, b}, killed) do
    case killed do
      %{^b => %{cause: cause}} when cause != a -> [{a, b} | sooner({a, cause}, killed)]
      _ -> [{a, b}]
    end
  end

  defp looks(nodes), do: Enum.group_by(nodes, & &1.looks, & &1.n)

  defp chains(groups) do
    for {_, list} <- groups, {a, b} <- Enum.zip(list, Enum.drop(list, 1)), do: {a, b}
  end

  # The DOWN of a monitor that found nobody is there when the monitor is
  # made: between that and the model's step for it nobody may look.
  defp nobody(nodes) do
    for %{n: made, nobody: refs} <- nodes,
        {p, _} = ref <- refs,
        told = Enum.find_value(nodes, :infinity, &(&1.n > made and ref in &1.told and &1.n)),
        %{looks: ^p, n: m} <- nodes,
        m > made and m < told,
        do: {m, made}
  end

  # (nobody sees when a monitor or a link is there, but by the end of the
  # process that it is for)
  defp signal(%{kind: kind} = e, _looks, _turns, ends, around)
       when kind in [:monitor, :linkreq, :unlinkreq] do
    arrived = if e.how == :arrived, do: [{e.cause, e.gone}], else: []

    case ends[e.to] do
      nil ->
        arrived

      died when died <= e.gone ->
        # (one who has ended first: nobody is told)
        if died > e.cause and (ends[e.from] || :infinity) < died,
          do: around.(e.cause, e.to) ++ arrived,
          else: [{died, e.cause} | arrived]

      _ ->
        around.(e.cause, e.to) ++ arrived
    end
  end

  defp signal(%{held: true, how: :arrived} = e, _looks, _turns, _ends, _around),
    do: [{e.cause, e.gone}]

  defp signal(%{held: true}, _looks, _turns, _ends, _around), do: []

  # (an exit with :normal, of which nobody hears)
  defp signal(%{idle: true} = e, _looks, _turns, _ends, _around),
    do: if(e.how == :arrived, do: [{e.cause, e.gone}], else: [])

  defp signal(e, looks, turns, ends, _around) do
    # (one that is of no use any more: its receiver has ended, or has taken
    # its monitor away)
    seen = Map.get(looks, e.to, []) ++ if(e.fatal, do: Map.get(turns, e.to, []), else: [])
    # (a receiver that has ended before it by something else)
    seen = if e.fatal and ends[e.to], do: [ends[e.to] | seen], else: seen
    before = for n <- seen, n < e.gone or (n == e.gone and e.how != :arrived), do: {n, e.cause}
    if e.how == :arrived, do: [{e.cause, e.gone} | before], else: before
  end

  # ---- an order

  # The one that keeps to the order of the trace where it can: each time
  # the first step of those that nothing is missing for.
  defp sort(todo, deps, done \\ [])
  defp sort([], _deps, done), do: {:ok, Enum.reverse(done)}

  defp sort(todo, deps, done) do
    left = MapSet.new(todo)

    case Enum.find(todo, &MapSet.disjoint?(Map.get(deps, &1, MapSet.new()), left)) do
      nil -> :cycle
      n -> sort(List.delete(todo, n), deps, [n | done])
    end
  end

  # Which signal it is: one that is a cause of something that the receiver
  # has before it.
  @spec refuse([signal()], map(), map(), map()) :: no_return()
  defp refuse(signals, deps, by_n, looks) do
    late =
      signals
      |> Enum.filter(&(not &1.held and &1.kind not in [:monitor, :linkreq, :unlinkreq]))
      |> Enum.sort_by(& &1.gone)
      |> Enum.find_value(fn e ->
        x =
          looks
          |> Map.get(e.to, [])
          |> Enum.filter(&(&1 > e.cause and &1 < e.gone and reaches?(deps, e.cause, &1)))
          |> Enum.min(fn -> nil end)

        x && {e, x}
      end)

    case late do
      {e, x} ->
        at = if e.gone == :infinity, do: x, else: e.gone

        cannot(
          at,
          "#{what(e)} was sent at step #{e.cause}, and #{e.to} has step #{x} (#{by_n[x].text}) before it. On a real node it is there when it is sent, and step #{x} comes after that also in every other order of the steps. The script can keep a message that the program sends with send, GenServer.cast or GenServer.reply, and take the step that sends any other signal later; neither helps here"
        )

      nil ->
        # (a monitor or a link of a process that has ended, or one that a
        # signal would have ended)
        {a, b} =
          Enum.min_by(
            for({b, all} <- deps, a <- all, a > b, reaches?(deps, b, a), do: {a, b}),
            fn {a, b} -> {a - b, b} end
          )

        cannot(
          a,
          "the effect of step #{b} (#{by_n[b].text}) is there at once on a real node, and step #{a} (#{by_n[a].text}) is before it in the trace. Step #{a} comes after step #{b} also in every other order of the steps"
        )
    end
  end

  # whether b comes after a in every order
  defp reaches?(deps, a, b), do: reaches?(deps, a, [b], MapSet.new())
  defp reaches?(_deps, _a, [], _seen), do: false

  defp reaches?(deps, a, [b | rest], seen) do
    cond do
      a == b -> true
      b in seen -> reaches?(deps, a, rest, seen)
      true -> reaches?(deps, a, Enum.to_list(Map.get(deps, b, [])) ++ rest, MapSet.put(seen, b))
    end
  end
end
