defmodule GlaPlus.Diagnosis do
  @moduledoc """
  Explains a counterexample by checking orders of synchronous reads and
  writes to one GenServer, or adjacent arrivals in one mailbox. Run on
  the original result before another check replaces its files.

  A separate TLC run chooses an order in the initial state and enforces
  it on server calls or mailbox arrivals. A passing order must reach a
  successful end with the property satisfied throughout. Distance counts
  pairs of operations that changed order, irrespective of other steps.
  """
  alias GlaPlus.{Check, Compiler, Scenario, TLC}
  alias GlaPlus.Diagnosis.Graph
  alias GlaPlus.TLC.{Output, Value}

  @max_calls 6
  @budget 15

  def budget(scenario), do: min(@budget, scenario.timeout)

  def run(result, scenario), do: elem(analyze(result, scenario), 1)

  @doc "Read the trace once for the graph and optional order comparison."
  def analyze(%Check{kind: :counterexample, violated: %{kind: kind}}, _scenario)
      when kind in [:eventually, :leads_to] do
    {nil,
     {:error,
      "a counterexample of #{kind}: is a run in which something never happens: there is no last step to explain, and no order to compare"}}
  end

  def analyze(%Check{kind: :counterexample, dir: dir} = result, scenario) when is_binary(dir) do
    scenario = Scenario.new(scenario)

    with {:ok, raw} <- File.read(Path.join(dir, "MC.out")),
         %{trace: trace, outcome: outcome} <- Output.parse(raw),
         {:ok, graph} <- Graph.from_trace(trace, result.trace, scenario) do
      comparison =
        with [] <- Scenario.ets_select_limits(scenario),
             true <-
               result.search == :exhaustive and scenario.properties == [] and
                 scenario.refines == [] and not Scenario.node_steps?(scenario),
             {:invariant, inv} <- outcome,
             :ok <- if(target?(result.violated, inv, scenario), do: :ok, else: :unsupported) do
          deadline = System.monotonic_time(:second) + budget(scenario)

          case operations(trace, scenario) do
            {:ok, ops} ->
              orders = interleave(Enum.group_by(ops, & &1.from, & &1.id))
              code = instrument(inv, orders, ops)

              with {:ok, ends} <- explore(dir, inv, code, deadline),
                   do: explain(ops, ends, result.property)

            {:error, reason} ->
              arrivals(graph, result, inv, deadline, reason)
          end
        else
          [limit] ->
            {:error, limit}

          false ->
            {:error,
             "requires exhaustive search with node steps apart and no temporal or refinement checks"}

          _ ->
            {:error, "requires a failed user-defined TLA+ or Elixir invariant or final law"}
        end

      {graph, comparison}
    else
      _ -> {nil, {:error, "no matching trace"}}
    end
  end

  def analyze(_, _), do: {nil, {:error, "needs a counterexample"}}

  defp target?(%{kind: :invariant, name: inv}, inv, scenario), do: inv in scenario.invariants

  defp target?(%{kind: kind, index: i}, inv, _) when kind in [:always, :finally],
    do: inv == "GlaElixir#{i}"

  defp target?(_, _, _), do: false

  @doc "Prints only orders and values observed in the two searches."
  def format(%{mailbox: q} = report) do
    order = fn ids -> Enum.map_join(ids, " → ", &Map.fetch!(report.messages, &1)) end

    """
    #{report.property} failed with this arrival order at #{q}
      #{order.(report.original)}

    Passing execution found by TLC with one adjacent reversal at #{q}
      #{order.(report.passing)}
    Only these arrivals were compared. Other process steps may also differ.
    """
  end

  def format(report) do
    calls = Map.new(report.operations, &{&1.id, &1})
    first = hd(report.operations)
    srv = first.server <> if(first.key, do: "[#{Value.term(first.key)}]", else: "")

    order = fn ids, values, locs ->
      Enum.zip([ids, values, locs])
      |> Enum.map_join("\n", fn {i, v, loc} ->
        op = calls[i]
        action = if op.kind == :read, do: "reads", else: "writes"
        "  ##{op.step}  #{op.from} #{action} #{v}    (#{loc})"
      end)
    end

    pairs = fn edges ->
      Enum.map_join(edges, " and ", fn {a, b} -> "##{calls[a].step} before ##{calls[b].step}" end)
    end

    changes = for {i, j} <- report.changed, do: {j, i}

    distance =
      if length(changes) == 1, do: "1 reversed pair", else: "#{length(changes)} reversed pairs"

    """
    #{report.property} failed with these operations on #{srv} (original trace steps)
    #{order.(Enum.map(report.operations, & &1.id), Enum.map(report.operations, & &1.value), Enum.map(report.operations, & &1.loc))}

    #{title(report)} found by TLC (#{distance})
    #{order.(report.passing, report.values, report.locations)}

    The passing execution has #{pairs.(changes)}.
    #{conclusion(report, pairs)}
    """
  end

  @doc false
  def title(%{excluded: []}), do: "Nearest passing execution"
  def title(_), do: "Passing execution with matching calls"

  @doc false
  def conclusion(report, pairs) do
    detail =
      if report.excluded == [],
        do: "Among completed orders checked, none passed with #{pairs.(report.slice)}.",
        else: excluded(report.excluded)

    detail <> " The comparison excludes runs that block or loop forever."
  end

  defp excluded(ends) do
    ends
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort()
    |> Enum.map_join(" ", fn {reason, failures} ->
      outcomes =
        failures
        |> Enum.map(fn failed -> if failed, do: "failed", else: "passed" end)
        |> Enum.uniq()
        |> Enum.sort()
        |> Enum.join(" and ")

      "Not compared: #{reason} (#{outcomes})."
    end)
  end

  # Match the actual request, callback reply and change of state. Never
  # deduce an operation from an English trace line or a function name.
  defp operations(trace, scenario) do
    clients = Enum.map(Keyword.keys(scenario.clients), &Atom.to_string/1)
    servers = Enum.map(Keyword.keys(scenario.servers), &Atom.to_string/1)

    calls =
      for [before, state] <- Enum.chunk_every(trace, 2, 1, :discard),
          {:rec, %{"act" => "recv"} = last} <- [state.vars["last"]] do
        operation(before.vars, state.vars, last, state.n - 1)
      end

    if length(calls) in 2..@max_calls and
         Enum.all?(calls, &(&1 != nil and &1.from in clients and &1.server in servers)) and
         length(Enum.uniq_by(calls, &{&1.server, &1.key})) == 1 and
         length(Enum.uniq_by(calls, & &1.from)) > 1 and
         Enum.any?(calls, &(&1.kind == :read)) and Enum.any?(calls, &(&1.kind == :write)) do
      {:ok, Enum.with_index(calls, 1) |> Enum.map(fn {op, id} -> Map.put(op, :id, id) end)}
    else
      reason =
        if length(calls) > @max_calls and Enum.all?(calls),
          do: "#{length(calls)} calls exceed the limit of #{@max_calls}",
          else:
            "requires two to six direct reads and writes by distinct clients on one server and key"

      {:error, reason}
    end
  end

  defp operation(
         before,
         after_step,
         %{
           "p" => server,
           "loc" => loc,
           "in" => {:rec, %{"k" => "call", "from" => caller, "req" => req}},
           "out" => ["ret", {:rec, %{"t" => [{:rec, %{"a" => "reply"}}, reply, new]}}]
         },
         step
       ) do
    old = Value.get(before["st"], server)

    kind =
      case req do
        {:rec, %{"a" => tag}} when tag in ["read", "get"] and old == reply and old == new ->
          {:read, tag, nil}

        {:rec, %{"t" => [{:rec, %{"a" => tag}}, ^new]}}
        when tag in ["write", "put", "set"] and reply == {:rec, %{"a" => "ok"}} ->
          {:write, tag, nil}

        {:rec, %{"t" => [{:rec, %{"a" => "get"}}, key]}} when new == old ->
          if key_code(key) && cell(old, key) == reply, do: {:read, "get", key}

        {:rec, %{"t" => [{:rec, %{"a" => "put"}}, key, v]}}
        when reply == {:rec, %{"a" => "ok"}} ->
          if key_code(key) && put?(old, new, key, v),
            do: {:write, "put", key}

        _ ->
          nil
      end

    if kind && Value.get(after_step["st"], server) == new do
      {access, tag, key} = kind

      %{
        from: Value.pid(caller),
        server: Value.pid(server),
        kind: access,
        tag: tag,
        key: key,
        loc: loc,
        step: step,
        value: cell(new, key)
      }
    end
  end

  defp operation(_, _, _, _), do: nil

  defp put?({:rec, %{"m" => {:fun, old}}}, {:rec, %{"m" => {:fun, new}}}, key, v) do
    old = Map.new(old)
    Map.has_key?(old, key) and Map.put(old, key, v) == Map.new(new)
  end

  defp put?(_, _, _, _), do: false

  defp key_code({:rec, %{"a" => name}}), do: "TAtom(#{Compiler.str(name)})"
  defp key_code({:rec, %{"i" => n}}), do: "TInt(#{n})"
  defp key_code(_), do: nil

  defp cell(state, nil), do: state
  defp cell(state, key), do: state |> Value.get("m") |> Value.get(key)

  defp interleave(groups) when map_size(groups) == 0, do: [[]]

  defp interleave(groups) do
    for {caller, [id | rest]} <- groups,
        remaining =
          if(rest == [], do: Map.delete(groups, caller), else: Map.put(groups, caller, rest)),
        tail <- interleave(remaining),
        do: [id | tail]
  end

  # The diagnostic variables belong to the VIEW: two otherwise equal
  # states that have followed different orders must stay distinct.
  defp explore(dir, inv, code, deadline) do
    remaining = deadline - System.monotonic_time(:second)

    if remaining <= 0,
      do: {:error, "comparison time budget exhausted"},
      else: search(dir, inv, code, remaining)
  end

  defp search(dir, inv, code, timeout) do
    dst = Path.join(dir, "diagnose-#{System.unique_integer([:positive])}")
    File.mkdir!(dst)

    for path <- Path.wildcard(Path.join(dir, "*.tla")) do
      File.cp!(path, Path.join(dst, Path.basename(path)))
    end

    file = Path.join(dst, "MC.tla")
    text = File.read!(file)
    cfg = File.read!(Path.join(dir, "MC.cfg"))
    lines = String.split(cfg, "\n")

    init = if "INIT GlaCoverInit" in lines, do: "GlaCoverInit", else: "Init"
    code = "GlaDiagStart == #{init}\n" <> code

    if "INIT #{init}" in lines and "NEXT Next" in lines and "VIEW view" in lines and
         "  #{inv}" in lines and "  GlaTerminalProbe" in lines do
      File.write!(file, Regex.replace(~r/^=+\s*\z/m, text, fn _ -> code <> "\n====\n" end))

      cfg =
        lines
        |> List.delete("  #{inv}")
        |> Enum.join("\n")
        |> String.replace("INIT #{init}\n", "INIT GlaDiagInit\n")
        |> String.replace("NEXT Next\n", "NEXT GlaDiagNext\n")
        |> String.replace("VIEW view\n", "VIEW GlaDiagView\n")
        |> String.replace("CHECK_DEADLOCK TRUE", "CHECK_DEADLOCK FALSE")
        |> String.replace("  GlaTerminalProbe\n", "  GlaDiagProbe\n")

      File.write!(Path.join(dst, "MC.cfg"), cfg)

      with {:finished, raw} <- TLC.run(dst, workers: 1, timeout: timeout),
           %{outcome: :no_error, terminals: ends} <- Output.parse(raw),
           false <- String.contains?(raw, ~w(GLA_CALL_CUT GLA_TIMER_CUT GLA_ETS_BATCH)) do
        {:ok, ends}
      else
        {:timeout, _} -> {:error, "order comparison timed out after #{timeout} s"}
        _ -> {:error, "the order check did not establish complete results"}
      end
    else
      {:error, "unsupported check configuration"}
    end
  rescue
    e in File.Error -> {:error, Exception.message(e)}
  end

  # Limit the second search to the original mailbox order and single
  # adjacent swaps with no recorded dependency between deliveries.
  # TLC must find an execution even if the graph missed a dependency.
  defp arrivals(graph, result, inv, deadline, reason) do
    events = Map.new(graph.events, &{&1.id, &1})

    by_mailbox =
      for {i, j, kind} <- graph.edges,
          kind in [:message, :cast],
          e = events[j],
          do: {e.proc, i, e.input}

    candidates =
      by_mailbox
      |> Enum.group_by(&elem(&1, 0))
      |> Enum.sort()
      |> Enum.map(fn {q, entries} ->
        original = Enum.map(entries, &elem(&1, 1))
        messages = Map.new(entries, fn {_, i, m} -> {i, mail(m)} end)

        if length(entries) in 2..12 and map_size(messages) == length(entries) and
             not Enum.any?(messages, fn {_, m} -> is_nil(m) end) and
             length(Enum.uniq(Map.values(messages))) == length(entries) do
          swaps =
            for {[a, b], k} <- Enum.with_index(Enum.chunk_every(original, 2, 1, :discard)),
                a not in Graph.slice(graph, b),
                do: original |> List.replace_at(k, b) |> List.replace_at(k + 1, a)

          if swaps != [], do: {q, original, swaps, messages}
        end
      end)
      |> Enum.reject(&is_nil/1)

    Enum.reduce_while(
      candidates,
      {:error, if(candidates == [], do: reason <> ". No matching mailbox", else: reason)},
      fn {q, original, swaps, messages}, {:error, why} ->
        code = mail_instrument(inv, [original | swaps], q, messages)

        case mailbox(result, inv, code, deadline, q, original, messages) do
          {:ok, _} = ok -> {:halt, ok}
          {:error, message} -> {:cont, {:error, why <> ". Mailbox #{q}: #{message}"}}
        end
      end
    )
  end

  defp mailbox(result, inv, code, deadline, q, original, messages) do
    with {:ok, ends} <- explore(result.dir, inv, code, deadline) do
      passes = for [order, false, order, "success"] <- ends, do: order

      cond do
        not Enum.any?(ends, &match?([^original, true, ^original, "success"], &1)) ->
          {:error, "no completed successful run matched the failing arrival order"}

        original in passes ->
          {:error, "the same arrival order also passes"}

        passes == [] ->
          {:error, "no successful completion passed with an adjacent reversal of these messages"}

        true ->
          {:ok,
           %{
             mailbox: q,
             original: original,
             passing: Enum.min(passes),
             property: result.property,
             messages: Map.new(messages, fn {id, {label, _}} -> {id, label} end)
           }}
      end
    end
  end

  defp mail({:rec, %{"k" => "info", "msg" => v} = m}) when map_size(m) == 2 do
    if code = payload(v), do: {Value.term(v), "Info(#{code})"}
  end

  defp mail({:rec, %{"k" => "cast", "req" => v} = m}) when map_size(m) == 2 do
    if code = payload(v), do: {"cast #{Value.term(v)}", "[k |-> \"cast\", req |-> #{code}]"}
  end

  defp mail(_), do: nil

  defp payload({:rec, %{"t" => vs}}) do
    codes = Enum.map(vs, &payload/1)
    if nil not in codes, do: "TTup(<<#{Enum.join(codes, ", ")}>>)"
  end

  defp payload(v), do: key_code(v)

  defp mail_instrument(inv, orders, q, messages) do
    matches =
      Enum.map_join(messages, "\n       [] ", fn {id, {_, code}} ->
        "gla_idx = #{id} -> msg = #{code}"
      end)

    """
    #{initial(inv, orders)}
    GlaDiagMail(gla_idx, msg) == CASE #{matches}
                                    [] OTHER -> FALSE
    GlaDiagNext ==
      /\\ Next
      /\\ gla_diag_failed' = (gla_diag_failed \\/ ~#{inv})
      /\\ UNCHANGED gla_diag_order
      /\\ (last'.p = #{q} /\\ last'.act \\in {"recv","receive","resume"}) =>
           Len(mbox'[#{q}]) < Len(mbox[#{q}])
      /\\ LET old == mbox[#{q}]
             new == mbox'[#{q}]
             n == Len(gla_diag_values)
         IN IF Len(new) > Len(old)
            THEN /\\ n < Len(gla_diag_order)
                 /\\ new = Append(old, new[Len(new)])
                 /\\ GlaDiagMail(gla_diag_order[n+1],new[Len(new)])
                 /\\ gla_diag_values' = Append(gla_diag_values,gla_diag_order[n+1])
            ELSE /\\ new = old \\/ (\\E j \\in DOMAIN old : new = RemoveAt(old,j))
                 /\\ UNCHANGED gla_diag_values
    #{probe(inv)}
    """
  end

  defp initial(inv, orders) do
    plans = Enum.map_join(orders, ", ", fn order -> "<<#{Enum.join(order, ", ")}>>" end)

    """
    VARIABLES gla_diag_order, gla_diag_values, gla_diag_failed
    GlaDiagView == <<view, gla_diag_order, gla_diag_values, gla_diag_failed>>
    GlaDiagInit == /\\ GlaDiagStart
                   /\\ gla_diag_order \\in {#{plans}}
                   /\\ gla_diag_values = <<>>
                   /\\ gla_diag_failed = ~#{inv}
    """
  end

  # (gla_diag_failed: the property was false in a state before this one.
  # Asked of this state here, and not of the next one in GlaDiagNext:
  # TLC takes far longer to evaluate a property compiled from Elixir for
  # a primed state inside the action.)
  defp probe(inv) do
    """
    GlaDiagEnd == IF SuccessTerminal THEN "success" ELSE IF NoCrash THEN "unfinished" ELSE "crash"
    GlaDiagProbe ==
      (halt = <<>> /\\ Ended) =>
        PrintT(<<"GLA_TERMINAL", <<gla_diag_order, gla_diag_failed \\/ ~#{inv}, gla_diag_values, GlaDiagEnd>>>>)
    """
  end

  defp instrument(inv, orders, ops) do
    matches =
      Enum.map_join(ops, "\n       [] ", fn op ->
        key = key_code(op.key)

        req =
          case {op.kind, key} do
            {:read, nil} ->
              ~s|msg.req = TAtom("#{op.tag}") /\\ ans = old /\\ old = val|

            {:write, nil} ->
              ~s|msg.req = TTup(<<TAtom("#{op.tag}"), val>>) /\\ ans = TAtom("ok")|

            {:read, k} ->
              ~s|msg.req = TTup(<<TAtom("get"), #{k}>>) /\\ ans = old.m[#{k}] /\\ old = val|

            {:write, k} ->
              [
                ~s|ans = TAtom("ok")|,
                "#{k} \\in DOMAIN old.m",
                ~s|msg.req = TTup(<<TAtom("put"), #{k}, val.m[#{k}]>>)|,
                "val = TMap([old.m EXCEPT ![#{k}] = val.m[#{k}]])"
              ]
              |> Enum.join(" /\\ ")
          end

        """
        gla_idx = #{op.id} -> #{req}
        """
        |> String.trim_trailing()
      end)

    srv = hd(ops).server
    callers = Enum.map_join(ops, ", ", & &1.from)

    # Constrain only the order of caller slots. A different callback
    # clause may implement the same operation. Keep other requests in
    # the search too. Once a caller has exhausted its slots (or there
    # is another receive), the rest is incomparable, marked by overflow.
    """
    #{initial(inv, orders)}
    GlaDiagCaller == <<#{callers}>>
    GlaDiagMatch(gla_idx, msg, old, val, ans) ==
      CASE #{matches}
           [] OTHER -> FALSE
    GlaDiagNext ==
      /\\ Next
      /\\ gla_diag_failed' = (gla_diag_failed \\/ ~#{inv})
      /\\ UNCHANGED gla_diag_order
      /\\ LET n == Len(gla_diag_values)
             size == Len(gla_diag_order)
             gla_remaining == {GlaDiagCaller[gla_diag_order[j]] : j \\in (n+1)..size}
             extra == [j \\in 1..(size+1) |-> <<FALSE, Nil, "">>]
         IN IF last'.act # "recv" \\/ n > size
            THEN UNCHANGED gla_diag_values
            ELSE IF last'.p # #{srv} \\/ last'.in.k # "call"
                 THEN gla_diag_values' = extra
                 ELSE IF last'.in.from \\notin gla_remaining
                      THEN gla_diag_values' = extra
                      ELSE LET gla_idx == gla_diag_order[n+1]
                               out == last'.out
                               gla_same == IF out[1] = "ret" /\\ IsTup(out[2], 3)
                                       THEN Elem(out[2],1) = TAtom("reply") /\\
                                            GlaDiagMatch(gla_idx, last'.in, st[#{srv}], st'[#{srv}], Elem(out[2],2))
                                       ELSE FALSE
                           IN /\\ last'.in.from = GlaDiagCaller[gla_idx]
                              /\\ gla_diag_values' = Append(gla_diag_values, <<gla_same, st'[#{srv}], last'.loc>>)
    #{probe(inv)}
    """
  end

  defp explain(ops, ends, property) do
    original = Enum.map(ops, & &1.id)

    {compared, other} =
      Enum.split_with(ends, fn [order, _, values, status] ->
        status == "success" and length(order) == length(values) and Enum.all?(values, &hd/1)
      end)

    excluded =
      for [_, failed, _, status] <- other, uniq: true do
        reason =
          case status do
            "success" -> "executions with different calls or call counts"
            "crash" -> "executions ending in an allowed crash"
            "unfinished" -> "executions with unfinished clients"
          end

        {reason, failed}
      end

    passes = for [order, false, value, "success"] <- compared, do: {order, value}
    key = hd(ops).key
    cells = fn values -> for [_, state, _] <- values, do: cell(state, key) end
    failures = for [^original, true, values, "success"] <- compared, do: cells.(values)

    cond do
      Enum.map(ops, & &1.value) not in failures ->
        {:error,
         String.trim(
           "no completed successful run matched the failing calls and values. " <>
             excluded(excluded)
         )}

      Enum.any?(passes, fn {o, _} -> o == original end) ->
        {:error, "the same call order also passes"}

      Enum.any?(other, fn [order, failed, values, status] ->
        status == "success" and order == original and not failed and
            length(values) == length(order)
      end) ->
        {:error, "the same caller order also passes with different calls. " <> excluded(excluded)}

      passes == [] and excluded != [] ->
        {:error, "No passing execution with matching calls. " <> excluded(excluded)}

      passes == [] ->
        {:error, "no passing order of these operations was found among completed runs"}

      true ->
        {passing, value} = Enum.min_by(passes, fn {o, v} -> {length(inversions(o)), o, v} end)

        {:ok,
         %{
           property: property,
           operations: Enum.map(ops, &Map.update!(&1, :value, fn v -> Value.term(v) end)),
           passing: passing,
           values: Enum.map(cells.(value), &Value.term/1),
           locations: Enum.map(value, &List.last/1),
           changed: inversions(passing),
           excluded: excluded,
           slice: if(excluded == [], do: slice(passes, ops), else: [])
         }}
    end
  end

  defp inversions(order) do
    for [i | rest] <- tails(order), j <- rest, i > j, do: {j, i}
  end

  defp tails([]), do: []
  defp tails([_ | t] = list), do: [list | tails(t)]

  # Keep just enough of the observed order to exclude every passing
  # order. Deleting any remaining edge would admit a passing witness.
  defp slice(passes, ops) do
    sets = Enum.map(passes, fn {o, _} -> MapSet.new(inversions(o)) end)
    all = Enum.reduce(sets, MapSet.new(), &MapSet.union/2)

    # Prefer keeping read/write pairs to pairs of like operations.
    by_kind = Map.new(ops, &{&1.id, &1.kind})
    edges = Enum.sort_by(all, fn {i, j} -> {by_kind[i] != by_kind[j], i, j} end)

    Enum.reduce(edges, all, fn edge, acc ->
      smaller = MapSet.delete(acc, edge)
      if Enum.all?(sets, &(not MapSet.disjoint?(&1, smaller))), do: smaller, else: acc
    end)
    |> Enum.sort()
  end
end
