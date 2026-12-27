defmodule GlaPlus.Diagnosis.Graph do
  @moduledoc """
  Dependencies recorded in one TLC trace. Step numbers match the printed
  trace. A slice follows incoming edges from a selected step, including
  earlier turns of each participating process. This is a partial graph.
  In particular the trace does not say which parts of the state an
  arbitrary property read, or which missing message caused a timeout.
  """

  alias GlaPlus.TLC.{Output, Value}

  @turns ~w(run recv receive resume started event reply timeout down fardown fartimeout gn_resume)
  @resources [
    {"timers", :timer},
    {"mons", :monitor},
    {"links", :link},
    {"flk", :link},
    {"conn", :connection},
    {"down", :node}
  ]

  def read(%{dir: dir, trace: [_ | _] = lines}, scenario) when is_binary(dir) do
    with {:ok, raw} <- File.read(Path.join(dir, "MC.out")) do
      from_trace(Output.parse(raw).trace, lines, scenario)
    else
      _ -> :unavailable
    end
  end

  def read(_, _), do: :unavailable

  @doc false
  def from_trace(trace, lines, scenario) do
    if is_list(lines) and length(trace) > 1 and
         Enum.map(tl(trace), & &1.n) == Enum.map(lines, & &1.n) and
         Enum.zip(tl(trace), lines)
         |> Enum.all?(fn {state, line} ->
           match?({:rec, %{"p" => _}}, state.vars["last"]) and
             Value.pid(Value.get(state.vars["last"], "p")) == line.proc
         end) do
      sites =
        for {site, pids} <- scenario.nodes, pid <- pids, into: %{}, do: {to_string(pid), site}

      {:ok, build(trace, lines, sites)}
    else
      :unavailable
    end
  end

  @doc false
  def build([initial | states], lines, sites) do
    cursor = %{
      prev: initial.vars,
      turns: %{},
      boxes:
        Map.new(entries(initial.vars["mbox"]), fn {q, ms} -> {q, Enum.map(ms, &{&1, nil})} end),
      resources: live_resources(initial.vars, nil),
      signals: %{},
      connections: %{},
      timers: %{},
      names: %{},
      terms: %{},
      tables: if(Enum.any?(states, & &1[:ets]), do: tables(initial.vars)),
      rows: %{},
      monitors: %{},
      tasks: %{},
      task_sources: %{},
      lives: %{},
      tick: nil,
      edges: [],
      gaps: []
    }

    {events, end_state} =
      Enum.zip(states, lines)
      |> Enum.map_reduce(cursor, fn
        {%{n: n, vars: vars} = state, line}, c ->
          {:rec, last} = vars["last"]
          act = last["act"]
          p = last["p"]
          i = n - 1
          turn = act in @turns

          event = %{
            id: i,
            proc: line.proc,
            site: site(vars, p) || sites[line.proc],
            act: act,
            loc: line.loc,
            text: line.text,
            input: last["in"]
          }

          c =
            if turn do
              c = edge(c, c.turns[p], i, :order)
              %{c | turns: Map.put(c.turns, p, i)}
            else
              c
            end

          c =
            c
            |> origins(vars, last, i)
            |> lifecycle(vars, p, i, act, turn)
            |> task(last, line.loc, i)
            |> mailboxes(vars, last, i)
            |> resources(vars, i)
            |> signals(vars, i, act)

          c =
            case act do
              "tick" -> %{edge(c, c.tick, i, :clock) | tick: i}
              "fire" -> edge(c, c.tick, i, :clock)
              _ -> c
            end

          {event, c} = ets(event, c, state, last)
          {event, %{c | prev: vars}}
      end)

    edges = end_state.edges |> Enum.uniq() |> Enum.sort()

    %{
      events: events,
      edges: edges,
      gaps: Enum.uniq(Enum.reverse(end_state.gaps)),
      parents: Enum.group_by(edges, &elem(&1, 1), fn {from, _, kind} -> {from, kind} end)
    }
  end

  @doc "All recorded predecessors of the selected steps, including the steps themselves."
  def slice(graph, steps) do
    # Every edge goes forward, so a single reverse walk suffices.
    Enum.reduce(Enum.reverse(graph.events), MapSet.new(List.wrap(steps)), fn e, ids ->
      if MapSet.member?(ids, e.id) do
        Enum.reduce(Map.get(graph.parents, e.id, []), ids, fn {from, _}, set ->
          MapSet.put(set, from)
        end)
      else
        ids
      end
    end)
  end

  def format(graph) do
    last = List.last(graph.events).id
    ids = slice(graph, last)
    unresolved = last in graph.gaps and MapSet.size(ids) == 1

    steps =
      for e <- graph.events, unresolved or MapSet.member?(ids, e.id) do
        inputs =
          Enum.map_join(Map.get(graph.parents, e.id, []), ", ", fn {from, kind} ->
            "#{kind} ##{from}"
          end)

        site = if e.site, do: "#{e.site}/", else: ""
        loc = if e.loc in ["", nil], do: "", else: " (#{e.loc})"

        "  ##{e.id} [#{site}#{e.proc}] #{e.text}#{loc}" <>
          if(inputs == "", do: "", else: " ← " <> inputs)
      end

    note =
      if graph.gaps == [],
        do: "",
        else: "\nUnresolved origins at steps " <> Enum.join(graph.gaps, ", ")

    heading =
      if unresolved,
        do: "No recorded origin for the final step. Showing the full trace for context.",
        else:
          "Recorded predecessors of the last step (partial graph, #{length(steps)} of #{length(graph.events)} steps)"

    heading <> "\n" <> Enum.join(steps, "\n") <> note <> shared_reads(graph.events)
  end

  # Readers of a common row need not be predecessors of one another.
  # Show them as context without adding edges or changing the slice.
  defp shared_reads(events) do
    events
    |> Enum.filter(& &1[:ets_read])
    |> Enum.group_by(& &1.ets_read)
    |> Enum.sort_by(fn {_, [e | _]} -> e.id end)
    |> Enum.map_join(fn {{from, _, table, key}, reads} ->
      if length(Enum.uniq_by(reads, & &1.proc)) > 1 do
        steps = Enum.map_join(reads, ", ", fn e -> "##{e.id} #{e.proc} (#{e.loc})" end)

        "\nETS #{Value.term(table)}, key #{Value.term(key)} last changed at ##{from} before reads by #{steps}"
      else
        ""
      end
    end)
  end

  defp edge(c, nil, _, _), do: c
  defp edge(c, from, i, kind) when from < i, do: %{c | edges: [{from, i, kind} | c.edges]}
  defp gap(c, i), do: %{c | gaps: [i | c.gaps]}

  defp site(vars, p) do
    vars["sys"] |> Value.get("place") |> Value.get(p) |> Value.get("a")
  end

  defp entries({:fun, entries}), do: entries
  defp entries(_), do: []

  # The heap files tables under their current owners. A transfer is
  # not a write, and a new table of the same name has a different id.
  defp tables(vars) do
    for {owner, heap} <- entries(vars["heap"]),
        {t, {:rec, %{"type" => "set", "id" => id, "keypos" => pos, "objs" => objects}}} <-
          entries(Value.get(heap, "tabs")),
        into: %{} do
      rows = Map.new(objects, fn obj -> {Enum.at(Value.get(obj, "t"), pos - 1), obj} end)
      {{site(vars, owner), t}, {id, rows}}
    end
  end

  defp ets(event, %{tables: nil} = c, _, _), do: {event, c}

  defp ets(event, c, state, last) do
    now = tables(state.vars)

    rows =
      for {name, {id, rows}} <- now, reduce: c.rows do
        changes ->
          old =
            case c.tables[name] do
              {^id, old} -> old
              _ -> %{}
            end

          for key <- Map.keys(old) ++ Map.keys(rows), old[key] != rows[key], reduce: changes do
            acc -> Map.put(acc, {name, id, key}, event.id)
          end
      end

    c = %{c | tables: now, rows: rows}

    case {state[:ets], last["out"]} do
      {{op, t, key}, ["yield"]} ->
        name = {site(state.vars, last["p"]), t}

        label = %{
          "EtsLookup" => "lookup",
          "EtsMember" => "member",
          "EtsLookupElement" => "lookup_element"
        }

        event = %{
          event
          | text: event.text <> " (:ets.#{label[op]} on #{Value.term(t)}, key #{Value.term(key)})"
        }

        # Keep the gap for a read folded into the same step as a change,
        # or for a table whose key comparison we cannot reconstruct.
        with {id, _} <- now[name],
             from when is_integer(from) and from < event.id <- rows[{name, id, key}] do
          event = Map.put(event, :ets_read, {from, id, t, key})
          {event, edge(c, from, event.id, :ets)}
        else
          _ -> {event, c}
        end

      _ ->
        {event, c}
    end
  end

  defp wait(c, p), do: c.prev["frame"] |> Value.get(p) |> Value.get("wait")

  defp origins(c, vars, last, i) do
    p = last["p"]

    # Match the action as well as Brief(o). For example a return from
    # "started" depends on the child's init, even when the caller's next
    # operation is local. Unknown actions and operations default to a gap.
    case {last["act"], last["out"]} do
      {act, out} when act in ~w(run recv receive resume) ->
        operation(c, p, out, i)

      {act, out} when act in ~w(started event gn_resume) ->
        operation(gap(c, i), p, out, i)

      {"down", ["exit", _]} ->
        if Value.get(vars["sys"], "ctmo") > Value.get(c.prev["sys"], "ctmo"),
          do: clock(c, i),
          else: exit_edge(c, Value.get(wait(c, p), "to"), i)

      {"fartimeout", ["callexit", _]} ->
        clock(c, i)

      {"timeout", ["timed_out"]} ->
        if Value.get(Value.get(wait(c, p), "after"), "i") == 0, do: c, else: clock(c, i)

      {"late", ["down", _]} ->
        case members(c.prev, "mons") -- members(vars, "mons") do
          [monitor] -> exit_edge(c, monitor |> Value.get("obj") |> Value.get("p"), i)
          _ -> gap(c, i)
        end

      {"fardown", ["callexit", _]} ->
        # mailboxes/3 follows the DOWN by its reference.
        c

      {"signal", ["signal", "mail"]} ->
        # signals/4 follows the message and connection.
        c

      {"signal", [arrival, _, _]} when arrival in ["gla_arrives", "gla_dropped"] ->
        # (async_signals: :all, the same inside a node)
        c

      {"tick", ["time", _]} ->
        c

      _ ->
        gap(c, i)
    end
  end

  defp operation(c, p, out, i) do
    case out do
      [op, _] when op in ~w(ret exit choose recv) ->
        c

      ["sys", op, _] when op in ~w(make_ref flag) ->
        c

      ["sys", op, [{:rec, %{"p" => target}} | _]] when op in ["alive", "gla_info_name"] ->
        if site(c.prev, p) == site(c.prev, target),
          do: local_target(c, p, target, i),
          else: gap(c, i)

      ["sys", op, [{:rec, %{"r" => ref}} | _]] when op in ["read_timer", "cancel_timer"] ->
        case c.timers[ref] do
          nil -> gap(c, i)
          from -> edge(c, from, i, :timer)
        end

      ["sys", op, [{:rec, %{"a" => name}} | _]]
      when op in ~w(whereis_a whereis_g register unregister) ->
        name_edge(c, p, name, i)

      [op, {:rec, %{"a" => name}}, _] when op in ~w(call cast send) ->
        name_edge(c, p, name, i)

      ["sys", "demonitor", [{:rec, %{"r" => ref}}, {:rec, %{"l" => opts}}]] ->
        # A DOWN can still be on its way after the monitor disappeared.
        if {:rec, %{"a" => "info"}} in opts,
          do: edge(gap(c, i), c.monitors[{p, ref}], i, :monitor),
          else: gap(c, i)

      ["sys", op, [key | _]] when op in ["pt_get", "pt_erase"] ->
        node = site(c.prev, p) || "nonode@nohost"
        edge(gap(c, i), c.terms[{node, key}], i, :persistent_term)

      ["sys", "monitor", [_, {:rec, %{"p" => target}} | _]] ->
        local_target(gap(c, i), p, target, i)

      ["sys", "nodes", _] ->
        here = site(c.prev, p)

        Enum.reduce(c.connections, c, fn {pair, from}, acc ->
          if here in pair, do: edge(acc, from, i, :connection), else: acc
        end)

      ["call", {:rec, %{"p" => target}}, _] ->
        # A remote call may fail before any delivery or DOWN is recorded.
        local_target(c, p, target, i)

      [op, {:rec, %{"p" => target}}, _] when op in ~w(cast send) ->
        # For a direct send the graph follows the queue or signal. A
        # dropped send can leave neither, for example after a disconnect.
        here = site(c.prev, p)
        there = site(c.prev, target)
        alive = Value.get(Value.get(c.prev["status"], target), "alive")

        if alive == true and (here == there or connected?(c.prev, here, there)),
          do: c,
          else: gap(c, i)

      _ ->
        gap(c, i)
    end
  end

  # Keep the gap: static names and unsuccessful registration attempts
  # can depend on facts outside the dynamic table.
  defp name_edge(c, p, name, i) do
    edge(gap(c, i), c.names[{site(c.prev, p), name}], i, :registration)
  end

  defp connected?(vars, here, there) do
    Enum.any?(members(vars, "conn"), fn {:set, sites} ->
      Enum.map(sites, &Value.get(&1, "a")) in [[here, there], [there, here]]
    end)
  end

  defp local_target(c, p, target, i) do
    alive = Value.get(Value.get(c.prev["status"], target), "alive")

    here = site(c.prev, p)
    there = site(c.prev, target)

    cond do
      here != there -> edge(gap(c, i), c.connections[Enum.sort([here, there])], i, :connection)
      alive == false -> exit_edge(c, target, i)
      alive == true -> c
      true -> gap(c, i)
    end
  end

  defp exit_edge(c, target, i) do
    case c.lives[target] do
      {:exit, from} -> edge(c, from, i, :exit)
      _ -> gap(c, i)
    end
  end

  defp clock(%{tick: nil} = c, i), do: gap(c, i)
  defp clock(c, i), do: edge(c, c.tick, i, :clock)

  defp lifecycle(c, vars, p, i, act, turn) do
    c =
      case {turn, act, c.lives[p]} do
        {true, _, {:spawn, j}} -> edge(%{c | lives: Map.delete(c.lives, p)}, j, i, :spawn)
        {_, "bury", {:exit, j}} -> edge(c, j, i, :exit)
        _ -> c
      end

    Enum.reduce(entries(vars["status"]), c, fn {q, status}, acc ->
      old = Value.get(acc.prev["status"], q)

      case {Value.get(old, "alive"), Value.get(status, "alive")} do
        {false, true} ->
          %{acc | turns: Map.delete(acc.turns, q), lives: Map.put(acc.lives, q, {:spawn, i})}

        {true, false} ->
          acc = if turn and p == q, do: acc, else: edge(acc, acc.turns[q], i, :order)
          %{acc | lives: Map.put(acc.lives, q, {:exit, i})}

        _ ->
          acc
      end
    end)
  end

  # Track queue positions, including repeated identical payloads. A turn
  # can consume and enqueue in the same step. A selective receive takes
  # the first identical matching entry. Never search backwards by value.
  defp mailboxes(c, vars, last, i) do
    Enum.reduce(entries(vars["mbox"]), c, fn {q, now}, acc ->
      queue = Map.get(acc.boxes, q, [])

      {acc, rest} =
        if last["p"] == q and last["act"] in ~w(receive recv resume event fardown) do
          case consumed(queue, last, acc) do
            nil ->
              {gap(acc, i), queue}

            idx ->
              {{msg, from}, rest} = List.pop_at(queue, idx)

              acc =
                if from, do: edge(acc, from, i, mail_kind(acc, q, msg, from)), else: gap(acc, i)

              {acc, rest}
          end
        else
          {acc, queue}
        end

      # A DOWN from a task can retire its alias while an earlier reply
      # stays in the queue. Preserve positions only for this exact rewrite.
      rest =
        case acc.task_sources[i] do
          {:task_down, ^q, ref, _} ->
            Enum.map(rest, fn
              {{:rec, %{"al" => ^ref} = msg}, from} -> {{:rec, Map.delete(msg, "al")}, from}
              entry -> entry
            end)

          _ ->
            rest
        end

      {acc, next} =
        cond do
          now == [] ->
            {acc, []}

          List.starts_with?(now, Enum.map(rest, &elem(&1, 0))) ->
            {acc, rest ++ Enum.map(Enum.drop(now, length(rest)), &{&1, i})}

          true ->
            # Alias rewriting, flushing and other opaque queue changes.
            {gap(acc, i), Enum.map(now, &{&1, nil})}
        end

      %{acc | boxes: Map.put(acc.boxes, q, next)}
    end)
  end

  # CallerDown takes a DOWN by the reference in the calling frame.
  # Its trace entry contains the exit reason but no input message.
  defp consumed(queue, %{"act" => "fardown", "p" => p}, c) do
    ref = Value.get(wait(c, p), "ref")

    Enum.find_index(queue, fn {msg, _} ->
      case msg |> Value.get("msg") |> Value.get("t") do
        [_, {:rec, %{"r" => ^ref}}, _, _, _] when ref != nil -> true
        _ -> false
      end
    end)
  end

  defp consumed(queue, last, _), do: Enum.find_index(queue, fn {msg, _} -> msg == last["in"] end)

  # Task.async sends the worker its owner's monitor alias. Only label
  # queue entries from this worker, never a lookalike {ref, result}.
  defp task(
         c,
         %{"p" => owner, "out" => ["send", {:rec, %{"p" => worker}}, msg]},
         "lib/task.ex:" <> _,
         i
       ) do
    with [{:rec, %{"p" => ^owner}}, {:rec, %{"r" => ref}}, {:rec, %{"r" => ref}}, _, _] <-
           Value.get(msg, "t"),
         true <-
           Enum.any?(members(c.prev, "mons"), fn m ->
             {Value.get(m, "by"), Value.get(m, "of"), Value.get(m, "ref")} == {owner, worker, ref}
           end) do
      c = edge(c, c.monitors[{owner, ref}], i, :monitor)
      %{c | tasks: Map.put(c.tasks, worker, {owner, ref})}
    else
      _ -> c
    end
  end

  defp task(c, %{"p" => worker} = last, _, i) do
    case {c.tasks[worker], last["act"], last["out"]} do
      {{owner, ref}, _,
       ["send", {:rec, %{"r" => ref}}, {:rec, %{"t" => [{:rec, %{"r" => ref}}, _]}}]} ->
        %{c | task_sources: Map.put(c.task_sources, i, {:task_reply, owner, ref})}

      {{owner, ref}, "bury", _} ->
        %{
          c
          | tasks: Map.delete(c.tasks, worker),
            task_sources: Map.put(c.task_sources, i, {:task_down, owner, ref, worker})
        }

      _ ->
        c
    end
  end

  defp mail_kind(c, q, msg, from) do
    case {c.task_sources[from], Value.get(Value.get(msg, "msg"), "t")} do
      {{:task_reply, ^q, ref}, [{:rec, %{"r" => ref}}, _]} ->
        :task_reply

      {{:task_down, ^q, ref, worker},
       [{:rec, %{"a" => "DOWN"}}, {:rec, %{"r" => ref}}, _, {:rec, %{"p" => worker}}, _]} ->
        :task_down

      _ ->
        mail_kind(msg)
    end
  end

  defp mail_kind(msg) do
    case Value.get(msg, "k") do
      "call" -> :call
      "reply" -> :reply
      "cast" -> :cast
      _ -> :message
    end
  end

  defp members(vars, key) do
    case Value.get(vars["sys"], key) do
      {:set, items} -> items
      _ -> []
    end
  end

  # A cut removes monitors and links as a side effect. They did not cause it.
  # In particular timer_sent changes the timer, then delivery consumes it.
  defp live_resources(vars, origin) do
    for {field, kind} <- @resources,
        item <- members(vars, field),
        into: %{},
        do: {{field, kind, item}, origin}
  end

  # A dead owner's name stops resolving before the burial step removes
  # its row. Attribute that change to the death, not to table cleanup.
  defp registrations(vars) do
    for [{:rec, %{"a" => name}}, pid] <- members(vars, "reg"),
        Value.get(Value.get(vars["status"], pid), "alive") == true,
        do: {{site(vars, pid), name}, pid}
  end

  defp changes(old, new), do: (old -- new) ++ (new -- old)

  defp resources(c, vars, i) do
    live = live_resources(vars, i)
    before = members(c.prev, "conn")
    after_step = members(vars, "conn")
    cut = before -- after_step != []

    # Keep the last change even after a cut or firing removed the
    # record. A subsequent nodes() or cancel_timer can observe its absence.
    connections =
      for {:set, sites} <- (before -- after_step) ++ (after_step -- before),
          reduce: c.connections do
        changes -> Map.put(changes, Enum.sort(Enum.map(sites, &Value.get(&1, "a"))), i)
      end

    names =
      for {key, _} <- changes(registrations(c.prev), registrations(vars)), reduce: c.names do
        acc -> Map.put(acc, key, i)
      end

    terms =
      for [[{:rec, %{"a" => node}}, key], _] <-
            changes(members(c.prev, "pt"), members(vars, "pt")),
          reduce: c.terms do
        acc -> Map.put(acc, {node, key}, i)
      end

    monitors =
      for m <- changes(members(c.prev, "mons"), members(vars, "mons")), reduce: c.monitors do
        acc -> Map.put(acc, {Value.get(m, "by"), Value.get(m, "ref")}, i)
      end

    old = members(c.prev, "timers")
    new = members(vars, "timers")

    timers =
      Enum.reduce(changes(old, new), c.timers, &Map.put(&2, Value.get(&1, "ref"), i))

    c =
      Enum.reduce(c.resources, c, fn {{_, kind, _} = key, from}, acc ->
        if Map.has_key?(live, key) or (cut and kind in [:monitor, :link]),
          do: acc,
          else: edge(acc, from, i, kind)
      end)

    %{
      c
      | connections: connections,
        names: names,
        terms: terms,
        monitors: monitors,
        timers: timers,
        resources: Map.merge(live, Map.take(c.resources, Map.keys(live)))
    }
  end

  # Passed renumbers the remaining signals from one sender to one
  # destination. Keep the FIFO order within a channel, independent of
  # the absolute positions. Only attribute an unambiguous delivery.
  defp signals(c, vars, i, act) do
    channels =
      members(vars, "doomed")
      |> Enum.group_by(fn [to, _, from | _] -> {from, to} end)
      |> Map.new(fn {key, ds} ->
        {key, Enum.sort_by(ds, &Enum.at(&1, 4)) |> Enum.map(&Enum.take(&1, 4))}
      end)

    keys = Enum.uniq(Map.keys(channels) ++ Map.keys(c.signals))

    {c, queues} =
      Enum.reduce(keys, {c, %{}}, fn key, {acc, queues} ->
        now = Map.get(channels, key, [])
        old = Map.get(c.signals, key, [])

        {acc, rest} =
          if length(old) == length(now) + 1 and act in ~w(signal killed erpc) and
               Enum.map(tl(old), &elem(&1, 0)) == now do
            {[to, _, sender, kind], from} = hd(old)
            acc = if from, do: edge(acc, from, i, :signal), else: gap(acc, i)

            acc =
              if kind == "mail" do
                pair = Enum.sort([site(c.prev, sender), site(c.prev, to)])
                edge(acc, c.connections[pair], i, :connection)
              else
                acc
              end

            {acc, tl(old)}
          else
            {acc, old}
          end

        cond do
          now == [] ->
            {acc, queues}

          List.starts_with?(now, Enum.map(rest, &elem(&1, 0))) ->
            next = rest ++ Enum.map(Enum.drop(now, length(rest)), &{&1, i})
            {acc, Map.put(queues, key, next)}

          true ->
            {gap(acc, i), Map.put(queues, key, Enum.map(now, &{&1, nil}))}
        end
      end)

    c =
      if act in ~w(signal killed erpc) and not Enum.any?(c.edges, &match?({_, ^i, :signal}, &1)),
        do: gap(c, i),
        else: c

    %{c | signals: queues}
  end
end
