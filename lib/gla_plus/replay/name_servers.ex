defmodule GlaPlus.Replay.NameServers do
  @moduledoc false
  # The steps of a trace that the name servers of `:global` take, for the
  # script of `GlaPlus.Replay.Nodes`.
  #
  # The script holds each real name server in front of the messages that
  # the model has a step for, and lets it handle one at the step. So a
  # step says which message of which server it is (`do: :gn_let`, ...),
  # and every step says what the name servers have after it (`gn:`, see
  # `view/2`), which the script compares with the real ones.
  #
  # A real server handles its mailbox in order, and a connection has one
  # order. A trace that has another one is refused here, but for one case:
  # the end of a connection comes from the server's own node and a report
  # from another one, so either can be first. Where the trace has the
  # report first the script keeps the `nodedown` back (`late`).
  #
  # A connection can end while names are exchanged over it. A server that
  # has the other one's last message (`resolved`) then applies the names
  # behind the end, before its `nodedown`: the script holds it in front of
  # that message, ends the connection and lets it go on at the step that
  # applies them. Where the trace has a server not apply them the message
  # is lost with the connection (`keeps`): the script does not pass it on.
  # After that the nodes are connected again by the process of :global that
  # had asked the other node for its lock ("locker"), once its own server has
  # told it that the exchange is over. Which of the two asks is a matter of
  # time on real nodes: the script lets one begin (`asks`).

  alias GlaPlus.Replay.Nodes
  alias GlaPlus.TLC.Value

  @steps ~w(gn_nodedown gn_down gn_lost gn_cut gn_write gn_sync gn_apply gn_resolve gn_resolved)

  # Without a global name, and with connect_all: false, the script starts
  # the nodes with `-connect_all false`: their name servers take no part.
  # These are the steps the model still has then.
  @left_out ~w(gn_nodedown gn_sync gn_apply)

  def step?(act), do: act in @steps
  def left_out?(act), do: act in @left_out

  def new(nodes, connect_all, on?, exchanges \\ %{}),
    do: %{
      on: on?,
      nodes: nodes,
      connect_all: connect_all,
      since: %{},
      sent: %{},
      cuts: %{},
      late: [],
      exchanges: exchanges,
      # the ends of an exchange whose connection has ended, {node, other},
      # while something of that is still to be handled
      broken: []
    }

  @doc """
  The exchanges of names that lose their connection when the names have
  been compared: at the step in which one begins the messages that are
  lost, at the step in which the connection ends who applies the names
  after that. `states`: `{n, before, vars}` for each step.
  """
  def exchanges(states), do: exchanges(states, nil, %{})

  defp exchanges([], _begun, acc), do: acc

  defp exchanges([{n, before, vars} | rest], begun, acc) do
    {old, ex} = {exchange(before), exchange(vars)}
    begun = if ex["on"] and not old["on"], do: n, else: begun

    if old["on"] and old["phase"] == "apply" and edge(old) in cut(before, vars) do
      late =
        for e <- edge(old), e in sites(old["todo"]), applies?(rest, e, edge(old) -- [e]), do: e

      lost =
        for e <- edge(old), e in sites(old["todo"]), e not in late, do: {hd(edge(old) -- [e]), e}

      {asks, early} = reconnects(edge(old), sites(old["todo"]), vars, rest)

      acc =
        acc
        |> Map.put({:cut, n}, late)
        |> Map.put({:begin, begun}, lost)
        |> Map.put({:asks, begun}, asks)

      acc = if early, do: Map.put(acc, {:early, early}, edge(old)), else: acc
      exchanges(rest, begun, acc)
    else
      exchanges(rest, begun, acc)
    end
  end

  # (before the nodedown, or not at all)
  defp applies?(states, e, [other]) do
    Enum.find_value(states, false, fn {_, before, vars} ->
      {:rec, last} = vars["last"]

      cond do
        last["act"] == "gn_apply" and late?(last) and Nodes.term(hd(last["in"])) == e -> true
        {e, other} in (pairs(before, "gnDowns") -- pairs(vars, "gnDowns")) -> :no
        true -> nil
      end
    end) == true
  end

  defp late?(last), do: match?([_, "late"], last["in"])

  # How the two ends of an exchange that was cut are connected again. Whose
  # locker has to ask the other node for its lock: that of the end whose
  # server is done first, if it is the one that connects. The other one, if
  # `lo` exchanges its names with a third node before `hi` answers (a
  # locker that has asked waits for the answer, to delete its lock).
  # Otherwise `lo`: its own lock is the first one it deletes. And the step
  # in which they are connected before either server is done, if there is
  # one: that is a locker that was still asking.
  defp reconnects([lo, hi] = ends, todo, vars, states) do
    told =
      for e <- ends, e not in todo or {e, hd(ends -- [e])} not in pairs(vars, "gnDowns"), do: e

    at_once = Enum.any?(set(vars["sys"], "connecting"), &(sites(&1) == ends))
    walk = %{told: told, linked: false, asks: nil, early: nil}

    walk =
      Enum.reduce_while(states, walk, fn {n, before, vars}, walk ->
        {:rec, last} = vars["last"]
        told = Enum.uniq(walk.told ++ told(last, ends, before, vars))
        now = not walk.linked and ends in Nodes.links(vars)
        ex = exchange(vars)

        walk =
          cond do
            now and (last["in"] == ["gn_early"] or (at_once and walk.told == [])) ->
              %{walk | early: walk.early || n}

            now and (match?(["gn_locker", _], last["in"]) or (at_once and length(walk.told) == 1)) ->
              %{walk | asks: hd(walk.told)}

            walk.asks == nil and ex["on"] and lo in edge(ex) and edge(ex) != ends ->
              %{walk | asks: hi}

            true ->
              walk
          end

        walk = %{walk | told: told, linked: walk.linked or now}
        {if(walk.linked and hi in told, do: :halt, else: :cont), walk}
      end)

    {walk.asks || lo, walk.early}
  end

  defp told(last, ends, before, vars) do
    applied =
      if last["act"] == "gn_apply" and late?(last), do: [Nodes.term(hd(last["in"]))], else: []

    for e <- ends,
        e in applied or
          {e, hd(ends -- [e])} in (pairs(before, "gnDowns") -- pairs(vars, "gnDowns")),
        do: e
  end

  @doc """
  A resolver that kills a process of its own node: the trace has the kill
  arrive at a later step, and on the node nothing can hold it. The script
  has the process end in the step of the resolver, if nobody in between
  can tell. What the name servers are told of its end is kept from them
  until the step in which the trace has it end.
  """
  def at_once(steps) do
    case Enum.split_while(steps, &(not match?(%{at_once: true}, &1))) do
      {_, []} ->
        steps

      {done, [%{kill: {_, loser} = kill} = step | rest]} ->
        {between, rest} =
          Enum.split_while(rest, &(not match?(%{want: {:gnexit, _, ^loser}, do: :arrive}, &1)))

        what =
          "the resolver of a global name runs on the node of #{loser} and kills it there at once"

        if rest == [],
          do: Nodes.cannot(step.n, "#{what}, and the trace has it still alive at the end")

        for other <- between, not unaware?(other, loser) do
          Nodes.cannot(
            step.n,
            "#{what}. In the trace it ends at step #{hd(rest).n}, after \"#{other.text}\" at step #{other.n}, and that step may depend on it"
          )
        end

        # The servers that handle the end before the names of this
        # exchange have it in front of them.
        {first, later} = told_first(loser, between ++ rest)

        if first != [] and later != [] do
          Nodes.cannot(
            step.n,
            "#{what}. The name server of #{elem(hd(first), 0)} handles its end before the exchanged names in the trace, and that of #{elem(hd(later), 0)} after them"
          )
        end

        early =
          for %{gn: gn, flying: flying} = s <- [step | between] do
            flying = Enum.reject(flying, &match?({:gnexit, _, ^loser}, &1))
            flying = if first == [], do: [{:down, loser, :any} | flying], else: flying

            in_front(%{s | gn: %{gn | kills: gn.kills -- [kill]}, flying: flying}, first)
          end

        [step | between] = early
        [arrives | rest] = rest
        step = Map.merge(step, %{at_once: loser, tell: Keyword.keys(first)})
        done ++ [step | between] ++ at_once([%{arrives | do: :nothing} | rest])
    end
  end

  # Of the name servers that handle the end of the process: those that do
  # so before they take the names of this exchange, and those that do not.
  # {site, the message}
  defp told_first(loser, steps) do
    told = Enum.flat_map(steps, &tells(&1, loser))

    told
    |> Enum.uniq_by(&elem(&1, 0))
    |> Enum.split_with(fn {site, _} = down ->
      Enum.find_value(steps, fn step ->
        cond do
          down in tells(step, loser) -> :before
          match?(%{do: :gn_apply, site: ^site}, step) -> :after
          true -> nil
        end
      end) == :before
    end)
  end

  defp tells(%{do: :gn_let, proc: loser, site: site, class: {:down, _} = down}, loser),
    do: [{site, down}]

  defp tells(%{do: :gn_apply, site: site, first: first, gn: gn}, loser) do
    for {:down, name} = down <- first,
        # (the name is gone in this step)
        gn.servers[site].names[name] != {:"$pid", loser},
        do: {site, down}
  end

  defp tells(_, _), do: []

  defp in_front(%{do: :gn_ready} = step, first) do
    ready =
      for {site, class} <- step.ready do
        case List.keyfind(first, site, 0) do
          {_, down} when class == :apply -> {site, down}
          _ -> {site, class}
        end
      end

    %{step | ready: ready}
  end

  defp in_front(step, _), do: step

  # the name servers' own steps, but for those that the end of a process
  # can come before; and the answer of a call that is done
  defp unaware?(%{do: act}, _) when act in [:gn_ready, :gn_apply, :gn_done, :nothing], do: true
  defp unaware?(%{do: :turn, op: "ret", proc: p}, loser), do: p != loser
  defp unaware?(_, _), do: false

  @doc "Two nodes are connected in step n, and no process has asked for it."
  def connects!(gn, n) do
    case gn.exchanges do
      %{{:early, ^n} => [a, b]} ->
        Nodes.cannot(
          n,
          "#{a} and #{b} are connected again before either name server has handled the end of their connection. Real name servers do that when the connection ends while a process of :global still asks for its locks; the script ends it when they have the locks"
        )

      _ ->
        :ok
    end
  end

  @doc "What the name servers of a state have (`broken`: see `new/4`)."
  def view(vars, nodes, broken \\ []) do
    rows = rows(vars)
    known = pairs(vars, "gnKnown")
    downs = pairs(vars, "gnDowns")

    %{
      servers:
        for n <- nodes, into: %{} do
          {n,
           %{
             known: Enum.sort(for {^n, m} <- known, do: m),
             downs: Enum.sort(for {^n, m} <- downs, do: m),
             names:
               for(r <- rows, site(r) == n, into: %{}, do: {Nodes.term(r["name"]), pid(r["pid"])})
           }}
        end,
      packets: Enum.sort(packets(vars)),
      # nobody has the lock of :global: no server may have one
      unlocked:
        not exchange(vars)["on"] and writes(vars) == [] and set(vars["sys"], "gnReach") == [] and
          broken == [],
      kills: Enum.sort(for {from, _, _, loser} <- kills(vars), do: {from, loser})
    }
  end

  # ---- the order in which things came to a server, or on a connection

  @doc "What has come to the name servers and the connections in step n."
  def track(%{on: false} = gn, _before, _vars, _n), do: gn

  def track(gn, before, vars, n) do
    keep = fn old, keys, value ->
      Map.new(keys, fn key -> {key, Map.get(old, key) || value.(key)} end)
    end

    sent = fn
      {_, _, {:lost_connection, _, _}} -> {n, 0}
      _ -> {n, 1}
    end

    %{
      gn
      | since: keep.(gn.since, pending(vars) ++ resolved(gn, vars, n), fn _ -> n end),
        sent: keep.(gn.sent, packets(vars), sent),
        cuts: Map.merge(gn.cuts, Map.new(cut(before, vars), &{&1, n})),
        broken: broken(gn, before, vars, n)
    }
  end

  # The names that a server still applies after the connection has ended
  defp resolved(gn, vars, n) do
    now = for e <- Map.get(gn.exchanges, {:cut, n}, []), do: e
    before = for {{e, {:resolved, _}}, _} <- gn.since, do: e

    for {:rec, %{"kind" => "gn_own"} = l} <- late(vars),
        e = Nodes.term(l["gn_at"]),
        e in now or e in before,
        do: {e, {:resolved, Nodes.term(l["from"])}}
  end

  # Until both servers have handled the end of the connection, and what
  # connects them again for their locks has done so, somebody has a lock.
  defp broken(gn, before, vars, n) do
    new =
      if is_map_key(gn.exchanges, {:cut, n}) do
        [a, b] = edge(exchange(before))
        [{a, b}, {b, a}]
      else
        []
      end

    connecting = for link <- set(vars["sys"], "connecting"), do: sites(link)
    downs = pairs(vars, "gnDowns")
    all = Enum.uniq(gn.broken ++ new)

    if Enum.any?(all, fn {a, b} -> {a, b} in downs or Enum.sort([a, b]) in connecting end),
      do: all,
      else: []
  end

  @doc "The connection over which names are exchanged ends in step n."
  def breaks(%{on: false}, _before, _n), do: nil

  def breaks(gn, before, n),
    do: if(is_map_key(gn.exchanges, {:cut, n}), do: edge(exchange(before)))

  # ---- the steps

  def step(act, base, last, before, vars, w, n)

  def step("gn_nodedown", base, _last, before, vars, w, n) do
    [{a, b}] = pairs(before, "gnDowns") -- pairs(vars, "gnDowns")
    late = {a, b} in w.gn.late
    # (one that was kept back comes behind all that is there)
    if late,
      do: free!(w.gn, a, n, "the end of the connection to #{b}"),
      else: first!(w.gn, a, {:nodedown, b}, n)

    quiet!(before, n, "the name server of #{a} handles the end of its connection to #{b}")

    if w.gn.connect_all and {a, b} not in pairs(before, "gnRemoving"),
      do: for(c <- w.gn.nodes -- [a, b], do: fresh!(before, a, c, n))

    Map.merge(base, %{do: :gn_let, site: a, class: {:nodedown, b}, late: late})
  end

  def step("gn_down", base, _last, before, vars, w, n) do
    [row] = rows(before) -- rows(vars)
    a = site(row)
    name = Nodes.term(row["name"])
    first!(w.gn, a, {:down, name}, n)
    home = Nodes.place(before, row["pid"])
    if home != a and not row["gone"], do: clear!(w, [{home, a}], n)
    ex = exchange(before)

    if Enum.any?(writes(before), &(a in sites(&1["todo"]))) or
         (ex["on"] and ex["phase"] == "apply" and a in sites(ex["todo"]) and
            name not in names(ex["dec"])),
       do:
         Nodes.cannot(
           n,
           "the name server of #{a} removes the name #{inspect(name)} of a process that has ended, and a change of names that the trace has it make later is in its mailbox before that"
         )

    Map.merge(base, %{do: :gn_let, site: a, class: {:down, plain(row["name"])}})
  end

  def step(act, base, _last, before, vars, w, n) when act in ["gn_lost", "gn_cut"] do
    {from, to, report} = packet = handled(act, before, vars, n)

    quiet!(before, n, "the name server of #{to} handles #{what(report, from)}")
    late = overtaken!(w.gn, to, n, what(report, from), before)
    mine = w.gn.sent[packet]

    for {{^from, ^to, other}, at} <- w.gn.sent, other != report, at < mine do
      Nodes.cannot(
        n,
        "#{what(report, from)} arrives at #{to}, and #{what(other, from)} was sent before it over the same connection (step #{elem(at, 0)}); the trace has that one arrive later, or not at all"
      )
    end

    # (what was sent after it is behind it)
    clear!(w, [{from, to}], elem(mine, 0), false, [], n)

    case report do
      {:lost_connection, ^to, a} -> fresh!(before, to, a, n)
      {:lost_connection, a, b} -> fresh!(before, to, if(b == to, do: a, else: b), n)
      {:remove_connection, _} -> fresh!(before, to, from, n)
    end

    Map.merge(base, %{
      do: :partition,
      over: {from, to},
      report: report,
      overtakes: late,
      stays: act == "gn_cut" and cut(before, vars) == []
    })
  end

  def step("gn_write", base, _last, before, vars, w, n) do
    [old] = writes(before) -- writes(vars)
    sites = sites(old["held"])
    # (the lock, the requests and their answers use these connections)
    clear!(w, both(sites), n)

    case writes(vars) -- writes(before) do
      [] ->
        Map.merge(base, %{do: :gn_written, by: base.proc})

      [new] ->
        case sites(old["todo"]) -- sites(new["todo"]) do
          [a] ->
            if old["cut"] != new["cut"], do: lost_write(n)
            Map.merge(base, %{do: :gn_let, site: a, class: write(old)})

          _ ->
            lost_write(n)
        end
    end
  end

  def step("gn_sync", base, last, before, vars, w, n) do
    old = exchange(before)
    ex = exchange(vars)
    begins = not old["on"]

    if last["in"] == ["unlock"],
      do: unlock(base, old, before, w, n),
      else: decide(base, old, ex, begins, before, vars, w, n)
  end

  def step("gn_resolve", base, _last, before, vars, w, n) do
    ex = exchange(vars)
    begins = not exchange(before)["on"]
    if begins, do: begin!(w, before, ex, n)

    Map.merge(base, %{
      do: :gn_resolve,
      begins: begins,
      sites: edge(ex),
      keeps: keeps(w.gn, n),
      asks: asks(w.gn, n)
    })
  end

  def step("gn_resolved", base, _last, before, _vars, w, n) do
    ex = exchange(before)
    clear!(w, both(involved(ex)), n)
    Map.merge(base, %{do: :gn_resolved, sites: edge(ex)})
  end

  def step("gn_apply", base, last, before, vars, w, n) do
    if late?(last),
      do: apply_late(base, last, before, vars, w, n),
      else: apply_names(base, last, before, vars, w, n)
  end

  # The connection is gone, and the server handles what it had from it.
  defp apply_late(base, last, before, vars, w, n) do
    a = Nodes.term(hd(last["in"]))

    case for({{^a, {:resolved, _} = item}, _} <- w.gn.since, do: item) do
      [item] -> first!(w.gn, a, item, n)
      _ -> Nodes.cannot(n, "the trace does not say which exchange of names #{a} still applies")
    end

    if Enum.any?(late(vars), &(&1 not in late(before))) do
      Nodes.cannot(
        n,
        "the name server of #{a} applies the names of an exchange whose connection has ended, and tells them to a third node: this is not replayed"
      )
    end

    Map.merge(base, %{do: :gn_late, site: a})
  end

  defp apply_names(base, last, before, vars, w, n) do
    a = Nodes.term(hd(last["in"]))
    old = exchange(before)
    ex = exchange(vars)
    if not old["on"], do: Nodes.cannot(n, "names are applied outside an exchange of names")
    [lo, hi] = edge(old)
    clear!(w, both(involved(old)), n, true, kills(before))

    if Enum.any?(late(before) ++ late(vars), &(not match?({:rec, %{"kind" => "gn_own"}}, &1))) do
      Nodes.cannot(
        n,
        "the exchanged names go to a node over a new connection (the one that the server of a node still listed is gone), after the lock of the exchange or without it: the name server of that node keeps or drops them by a lock that the trace does not show, so this is not replayed"
      )
    end

    if ex["on"] and (old["ga"] != ex["ga"] or old["gb"] != ex["gb"]) do
      Nodes.cannot(
        n,
        "the name server of #{a} applies the exchanged names while a connection of one of the nodes is gone or comes back: this is not replayed"
      )
    end

    # The process of a name that the exchange replaces can be dead: the
    # real server has the DOWN before the names, and takes both here.
    before_it =
      for {^a, item} <- pending(before) do
        case item do
          {:down, name} ->
            row = Enum.find(rows(before), &(site(&1) == a and Nodes.term(&1["name"]) == name))

            if {a, item} in pending(vars),
              do: busy!(w.gn, a, n),
              else: {:down, plain(row["name"])}

          _ ->
            busy!(w.gn, a, n)
        end
      end

    if length(before_it) > 1, do: busy!(w.gn, a, n)

    Map.merge(base, %{
      do: :gn_apply,
      site: a,
      first: before_it,
      # (a third node is told by the locker of the node that lists it)
      told_by:
        if(a in [lo, hi],
          do: [],
          else: for({e, g} <- [{lo, old["ga"]}, {hi, old["gb"]}], a in sites(g), do: e)
        )
    })
  end

  # Everything is applied: the lockers of the two nodes delete their lock
  # on every node that was part of the exchange.
  defp unlock(base, old, before, w, n) do
    if old["phase"] != "unlock" or set(old["todo"]) != [],
      do: Nodes.cannot(n, "the lock of an exchange of names is released before its end")

    clear!(w, both(involved(old)), n, true, kills(before))
    Map.merge(base, %{do: :gn_unlock, edge: edge(old), sites: involved(old)})
  end

  defp decide(base, old, ex, begins, before, vars, w, n) do
    if begins, do: begin!(w, before, ex, n)
    [lo, hi] = edge(ex)
    keeps = keeps(w.gn, n)
    # (these do not get the names)
    lost = for {_, e} <- lost(w.gn, before, n), do: e

    if ex["phase"] == "apply" do
      clear!(w, both(involved(ex)), n, true, kills(before))

      ready =
        for a <- [lo, hi] -- lost, not Enum.any?(kills(before), &(elem(&1, 1) == a)) do
          case for({^a, item} <- pending(before), do: item) do
            [] ->
              {a, :apply}

            [{:down, name}] = item ->
              if name in names(old["dec"]), do: {a, hd(item)}, else: busy!(w.gn, a, n)

            _ ->
              busy!(w.gn, a, n)
          end
        end

      Map.merge(base, %{
        do: :gn_ready,
        begins: begins,
        sites: [lo, hi],
        ready: ready,
        keeps: keeps,
        asks: asks(w.gn, n)
      })
    else
      case kills(vars) -- kills(before) do
        [{from, _, _, loser}] ->
          # The resolver runs on the node of the process that `lo` has the
          # name for. If that is the one to be killed, no connection is
          # between them.
          [name] = names(ex["dec"]) -- names(old["dec"])

          at_once =
            Enum.any?(
              rows(before),
              &(Nodes.term(&1["site"]) == lo and plain(&1["name"]) == name and
                  match?({:mv, _}, &1["pid"]) and Nodes.name(&1["pid"]) == loser)
            )

          Map.merge(base, %{
            do: :gn_decide,
            begins: begins,
            sites: [lo, hi],
            kill: {from, loser},
            at_once: at_once,
            tell: [],
            keeps: keeps,
            asks: asks(w.gn, n)
          })

        _ ->
          Nodes.cannot(
            n,
            "a conflict of two global names that :global.random_notify_name or :global.notify_all_name decides is not replayed: the model has the message in the mailbox at this step, and on real nodes it is on the connection"
          )
      end
    end
  end

  # The last messages that are lost with the connection, {from, to}: of the
  # exchange that begins in step n, or of the one that is under way
  defp keeps(gn, n), do: Map.get(gn.exchanges, {:begin, n}, [])

  # Whose locker is to ask first, in such an exchange
  defp asks(gn, n), do: Map.get(gn.exchanges, {:asks, n})

  defp lost(gn, before, n) do
    if exchange(before)["on"] do
      begun = for {{:begin, at}, _} <- gn.exchanges, at < n, do: at
      ended = for {{:cut, at}, _} <- gn.exchanges, at < n, do: at
      at = Enum.max(begun, fn -> nil end)
      if at != nil and not Enum.any?(ended, &(&1 > at)), do: keeps(gn, at), else: []
    else
      keeps(gn, n)
    end
  end

  @doc """
  What is known of a step of any kind: the messages of name servers that
  the model leaves out, since they change nothing (`quiet`).
  """
  def quiet_downs(%{on: false}, _before, _vars, _n), do: []

  def quiet_downs(gn, before, vars, n) do
    cut = cut(before, vars)

    if cut != [] do
      if is_map_key(gn.exchanges, {:cut, n}),
        do: breaks!(before, n),
        else: quiet!(before, n, "a connection ends")

      for [a, b] <- cut, {x, y} <- [{a, b}, {b, a}] do
        if is_map_key(gn.since, {x, {:nodedown, y}}) and
             {x, y} in pairs(before, "gnDowns") do
          Nodes.cannot(
            n,
            "the connection between #{a} and #{b} ends a second time before the name server of #{x} has handled its first end: this is not replayed"
          )
        end

        for {^x, ^y, report} <- packets(vars) do
          Nodes.cannot(
            n,
            "the connection between #{a} and #{b} ends, and the trace has #{what(report, x)} arrive after that: the script ends a connection on both nodes at once, with what is on it"
          )
        end
      end
    end

    for [a, b] <- cut,
        {x, y} <- [{a, b}, {b, a}],
        {x, y} not in pairs(vars, "gnDowns"),
        do: {x, {:nodedown, y}}
  end

  @doc "A request of p to :global: the changes of names it makes at once."
  def request(op, p, before, vars, w, n) do
    a = Nodes.place(before, p)

    cond do
      not w.gn.on ->
        []

      op in ["gn_register", "gn_replace"] or
          (op == "gn_remove" and (rows(before) != rows(vars) or writes(before) != writes(vars))) ->
        sites = [a | for({^a, m} <- pairs(before, "gnKnown"), do: m)]
        quiet!(before, n, "a global name is registered or removed")
        for site <- sites, do: free!(w.gn, site, n, "the request of #{Nodes.name(p)}")
        clear!(w, both(sites), n)

        if rows(before) == rows(vars) do
          []
        else
          case rows(vars) -- rows(before) do
            [row | _] -> [{a, write(row)}]
            [] -> [{a, write(%{"name" => gone(before, vars), "pid" => nil})}]
          end
        end

      op == "gn_sync" ->
        free!(w.gn, a, n, "the request of #{Nodes.name(p)}")
        []

      true ->
        []
    end
  end

  @doc "A lock server, which is the name server, is asked at step n."
  def asked!(%{on: false}, _site, _n), do: :ok
  def asked!(gn, site, n), do: free!(gn, site, n, "a request for a lock")

  @doc "A signal that was sent at step `born` arrives from a to b."
  def behind!(gn, {a, b}, born, what, n) do
    for {{^a, ^b, report}, {at, _}} <- gn.sent, at < born do
      Nodes.cannot(
        n,
        "#{what} arrives, and #{what(report, a)} was sent before it over the same connection (step #{at}); the trace has that one arrive later, or not at all"
      )
    end

    :ok
  end

  # ---- what real name servers cannot do

  # The exchange over the connection of the two nodes begins.
  defp begin!(w, before, ex, n) do
    [lo, hi] = edge(ex)
    ga = sites(ex["ga"])
    gb = sites(ex["gb"])
    sites = involved(ex)
    if writes(before) != [], do: quiet!(before, n, "names are exchanged")

    if ga -- (ga -- gb) != [] do
      Nodes.cannot(
        n,
        "#{lo} and #{hi} exchange names, and both list a third node: this is not replayed"
      )
    end

    owners = fn a ->
      for r <- rows(before), site(r) == a, into: %{}, do: {Nodes.term(r["name"]), r["pid"]}
    end

    {mine, his} = {owners.(lo), owners.(hi)}

    if Enum.count(mine, fn {name, pid} -> Map.get(his, name, pid) != pid end) > 1 do
      Nodes.cannot(
        n,
        "#{lo} and #{hi} have more than one global name with two owners: real name servers decide all of them in one go, in an order of their own"
      )
    end

    for a <- sites, do: free!(w.gn, a, n, "the exchange of names")
    clear!(w, both(sites), n)
  end

  # The connection of an exchange ends. (A third node would be told of the
  # names by those who apply them, and have its own message of that.)
  defp breaks!(before, n) do
    ex = exchange(before)

    if writes(before) != [],
      do: quiet!(before, n, "the connection of an exchange of names ends")

    if involved(ex) != edge(ex) do
      Nodes.cannot(
        n,
        "the connection between #{Enum.join(edge(ex), " and ")} ends while they exchange names, and a third node takes part in that: this is not replayed"
      )
    end
  end

  # Neither a registration nor an exchange is under way.
  defp quiet!(vars, n, what) do
    if writes(vars) != [] or exchange(vars)["on"] do
      Nodes.cannot(
        n,
        "#{what} while a registration or an exchange of names is under way between the name servers: this is not replayed"
      )
    end
  end

  # (is_node_potentially_known: whether a server has had the first message
  # of the other one is not in the model's state, and the trace takes one)
  defp fresh!(vars, a, b, n) do
    if {a, b} in pairs(vars, "gnFresh") and {a, b} not in pairs(vars, "gnKnown") do
      Nodes.cannot(
        n,
        "the name server of #{a} acts on a connection to #{b} over which no names have been exchanged: what it does depends on how far the two have come, which the trace does not say"
      )
    end
  end

  defp free!(gn, a, n, what) do
    case Enum.sort(for {{^a, item}, at} <- gn.since, {a, item} not in downs(gn), do: {at, item}) do
      [] ->
        :ok

      [{at, item} | _] ->
        Nodes.cannot(
          n,
          "#{what} comes to the name server of #{a}, which has #{what(item)} in its mailbox since step #{at}; the trace has it handle that later, or not at all, and the script cannot force that order"
        )
    end
  end

  # A report, or a request to disconnect, comes from another node than the
  # `nodedown` that the server has not handled yet. (Not so the DOWN of a
  # process: that is not told apart here.) The script can keep the nodedown
  # back as long as the two nodes do not connect again.
  defp overtaken!(gn, a, n, what, before) do
    case for {{^a, item}, _} <- gn.since, {a, item} not in downs(gn), do: item do
      [] ->
        []

      items ->
        if Enum.all?(items, &match?({:nodedown, _}, &1)) do
          for {:nodedown, b} <- items do
            if Enum.sort([a, b]) in Nodes.links(before) do
              Nodes.cannot(
                n,
                "#{what} is handled before the end of an earlier connection of #{a} to #{b}, and the two are connected again: the script cannot force that order"
              )
            end

            {a, b}
          end
        else
          free!(gn, a, n, what)
        end
    end
  end

  defp downs(gn), do: for({a, b} <- gn.late, do: {a, {:nodedown, b}})

  @doc "The nodes whose nodedown the script keeps back, for each server."
  def late(%{overtakes: more}, gn), do: %{gn | late: Enum.uniq(gn.late ++ more)}
  def late(_, gn), do: gn

  @doc "The script does not keep a nodeup in its place then."
  def together!(late, steps, links) do
    Enum.reduce(steps, links, fn step, links ->
      now = step.links || links
      for link <- now -- links, {a, b} <- late, a in link, do: apart!(link, a, b, step.n)
      now
    end)

    :ok
  end

  @spec apart!([atom()], atom(), atom(), term()) :: no_return()
  defp apart!(link, a, b, n) do
    Nodes.cannot(
      n,
      "#{Enum.join(link, " and ")} connect, and in this trace the name server of #{a} handles the end of its connection to #{b} later than a report: the script cannot force that order on a node that connects again"
    )
  end

  defp busy!(gn, a, n), do: free!(%{gn | late: []}, a, n, "the exchange of names")

  # The item has to be the first of its server's mailbox.
  defp first!(gn, a, item, n) do
    mine = Map.fetch!(gn.since, {a, item})

    for {{^a, other}, at} <- gn.since,
        other != item,
        at < mine or (at == mine and not ahead?(item, other)) do
      Nodes.cannot(
        n,
        "the name server of #{a} handles #{what(item)}, and it has #{what(other)} in its mailbox too, since step #{at}: " <>
          if(at < mine,
            do: "it handles that first, and the trace has it do so later, or not at all",
            else: "the order of the two is not known"
          )
      )
    end
  end

  # (of what comes in one step: the names have been there before that)
  defp ahead?({:down, _}, {:nodedown, _}), do: true
  defp ahead?({:resolved, _}, _), do: true
  defp ahead?(_, _), do: false

  # Nothing of the program is on its way, nor (unless `reports` is false)
  # a report of a name server: what the name servers send each other over
  # these connections would be behind it.
  # (`before`: sent before that step)
  defp clear!(w, pairs, before, reports \\ true, except \\ [], n \\ nil) do
    n = n || before
    except = for {_, _, key, _} <- except, do: key

    for {a, b} = over <- pairs do
      on_wire =
        for e <- w.on ++ Map.get(w.void, over, []),
            e.born < before and on_wire?(e, over, w) and e.key not in except,
            do: e

      case Enum.min_by(on_wire, & &1.id, fn -> nil end) do
        nil ->
          :ok

        e ->
          Nodes.cannot(
            n,
            "#{Nodes.what(e)} is on the connection from #{a} to #{b} since step #{e.born}, ahead of what the name servers send each other over it for this step; the trace has it arrive later, or not at all"
          )
      end

      if reports do
        for {{^a, ^b, report}, {at, _}} <- w.gn.sent do
          Nodes.cannot(
            n,
            "#{what(report, a)} is on the connection from #{a} to #{b} since step #{at}, ahead of what the name servers send each other over it for this step; the trace has it arrive later, or not at all"
          )
        end
      end
    end

    :ok
  end

  # (a message that nobody waits for any more is still on the connection,
  # until something behind it arrives or the connection ends)
  defp on_wire?(e, {a, b} = over, w) do
    e.wire and e.over == over and e.real == nil and
      Map.get(w.gn.cuts, Enum.sort([a, b]), 0) < e.born and
      (e.gone == :infinity or
         (e.how == :void and e.kind == :mail and
            Map.get(w.last_arrived, over, -1) <= e.id))
  end

  defp both(sites), do: for(a <- sites, b <- sites, a != b, do: {a, b})

  @spec lost_write(integer()) :: no_return()
  defp lost_write(n) do
    Nodes.cannot(
      n,
      "a registration whose connection to one of the nodes has ended goes on: this is not replayed"
    )
  end

  # ---- reading a state

  defp handled(act, before, vars, n) do
    kind = if act == "gn_lost", do: :lost_connection, else: :remove_connection

    case packets(before) -- packets(vars) do
      [one] ->
        one

      # (with a connection what was on it went too)
      gone ->
        case Enum.filter(gone, &(elem(elem(&1, 2), 0) == kind)) do
          [one] ->
            one

          _ ->
            Nodes.cannot(
              n,
              "the trace does not identify a single report of a :global name server"
            )
        end
    end
  end

  defp packets(vars) do
    lost =
      for [a, b, x, y] <- set(vars["sys"], "gnLost"),
          do: {Nodes.term(a), Nodes.term(b), {:lost_connection, Nodes.term(x), Nodes.term(y)}}

    lost ++
      for [a, b | _] <- set(vars["sys"], "gnCuts"),
          do: {Nodes.term(a), Nodes.term(b), {:remove_connection, Nodes.term(a)}}
  end

  # what is in a server's mailbox and has a step of its own
  defp pending(vars) do
    for({a, b} <- pairs(vars, "gnDowns"), do: {a, {:nodedown, b}}) ++
      for r <- rows(vars),
          r["gone"] or not Nodes.alive?(vars, Nodes.name(r["pid"])),
          do: {site(r), {:down, Nodes.term(r["name"])}}
  end

  # the kills of the default resolver that have not arrived
  defp kills(vars) do
    for [to, _, from, "gnexit" | _] = d <- Nodes.doomed(vars) do
      {Nodes.place(vars, from), Nodes.place(vars, to), Nodes.signal_key(d), Nodes.name(to)}
    end
  end

  defp gone(before, vars) do
    [row | _] = rows(before) -- rows(vars)
    row["name"]
  end

  defp write(%{"name" => name, "pid" => pid}),
    do: {:write, plain(name), if(match?({:mv, _}, pid), do: {:pid, Nodes.name(pid)})}

  defp pid(pid), do: {:"$pid", Nodes.name(pid)}
  defp plain(term), do: Nodes.plain(term)

  defp rows(vars), do: for({:rec, r} <- set(vars["sys"], "gn"), do: r)
  defp late(vars), do: set(vars["sys"], "gnLate")
  defp writes(vars), do: for({:rec, r} <- set(vars["sys"], "gnWrites"), do: r)
  defp site(row), do: Nodes.term(row["site"])
  defp names(set), do: for({:rec, d} <- set(set), do: Nodes.term(d["name"]))
  defp sites(set), do: set |> set() |> Enum.map(&Nodes.term/1) |> Enum.sort()
  defp involved(ex), do: Enum.uniq(edge(ex) ++ sites(ex["ga"]) ++ sites(ex["gb"]))
  defp edge(ex), do: sites(ex["edge"])

  defp exchange(vars) do
    {:rec, ex} = Value.get(vars["sys"], "gnEx")
    ex
  end

  defp pairs(vars, key),
    do: for([a, b] <- set(vars["sys"], key), do: {Nodes.term(a), Nodes.term(b)})

  defp set(sys, key), do: set(Value.get(sys, key))
  defp set({:set, list}), do: list
  defp set(_), do: []

  defp cut(before, vars), do: Nodes.links(before) -- Nodes.links(vars)

  # ---- in words

  defp what({:nodedown, m}), do: "the end of its connection to #{m}"
  defp what({:resolved, m}), do: "the names it has exchanged with #{m}"
  defp what({:down, name}), do: "the end of the process with the name #{inspect(name)}"

  defp what({:lost_connection, a, b}, from),
    do: "the report of #{from} that #{a} has lost its connection to #{b}"

  defp what({:remove_connection, _}, from), do: "the request of #{from} to disconnect"
end
