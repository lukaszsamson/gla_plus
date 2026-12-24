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

  def run(result, scenario), do: elem(analyze(result, scenario), 1)

  @doc "Read the trace once for the graph and optional order comparison."
  def analyze(%Check{kind: :counterexample, dir: dir} = result, scenario) when is_binary(dir) do
    scenario = Scenario.new(scenario)

    with {:ok, raw} <- File.read(Path.join(dir, "MC.out")),
         %{trace: trace, outcome: outcome} <- Output.parse(raw),
         {:ok, graph} <- Graph.from_trace(trace, result.trace, scenario) do
      comparison =
        with true <-
               result.search == :exhaustive and scenario.properties == [] and
                 scenario.refines == [] and not Scenario.node_steps?(scenario),
             {:invariant, inv} <- outcome,
             true <- target?(result.violated, inv, scenario) do
          case operations(trace, scenario) do
            {:ok, ops} ->
              orders = interleave(Enum.group_by(ops, & &1.from, & &1.id))
              code = instrument(inv, orders, ops)

              with {:ok, ends} <- explore(dir, inv, code, scenario.timeout),
                   do: explain(ops, ends, result.property)

            _ ->
              arrivals(graph, result, scenario, inv)
          end
        else
          _ -> {:error, "needs an exhaustive invariant or final-law search with node steps apart"}
        end

      {graph, comparison}
    else
      _ -> {nil, {:error, "no matching trace"}}
    end
  end

  def analyze(_, _), do: {nil, {:error, "needs a counterexample"}}

  defp target?(%{kind: :invariant, name: inv}, inv, scenario), do: inv in scenario.invariants
  defp target?(%{kind: :finally, index: i}, inv, _), do: inv == "GlaElixir#{i}"
  defp target?(_, _, _), do: false

  @doc "Prints only orders and values observed in the two searches."
  def format(%{mailbox: q} = report) do
    order = fn ids -> Enum.map_join(ids, " → ", &Map.fetch!(report.messages, &1)) end

    """
    #{report.property} failed with this arrival order at #{q}
      #{order.(report.original)}

    Passing execution found by TLC with one adjacent reversal at #{q}
      #{order.(report.passing)}
    Other process steps may also differ.
    """
  end

  def format(report) do
    calls = Map.new(report.operations, &{&1.id, &1})
    first = hd(report.operations)
    srv = first.server <> if(first.key, do: "[#{Value.term(first.key)}]", else: "")

    order = fn ids, values ->
      Enum.zip(ids, values)
      |> Enum.map_join("\n", fn {i, v} ->
        op = calls[i]
        action = if op.kind == :read, do: "reads", else: "writes"
        "  ##{op.step}  #{op.from} #{action} #{v}    (#{op.loc})"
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
    #{order.(Enum.map(report.operations, & &1.id), Enum.map(report.operations, & &1.value))}

    Nearest passing execution found by TLC (#{distance})
    #{order.(report.passing, report.values)}

    The passing execution has #{pairs.(changes)}.
    Among completed orders checked, none passed with #{pairs.(report.slice)}.
    """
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
      :unsupported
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

        {:rec, %{"t" => [{:rec, %{"a" => tag}}, ^new]}} when tag in ["write", "put", "set"] ->
          {:write, tag, nil}

        {:rec, %{"t" => [{:rec, %{"a" => "get"}}, key]}} when new == old ->
          if key_code(key) && cell(old, key) == reply, do: {:read, "get", key}

        {:rec, %{"t" => [{:rec, %{"a" => "put"}}, key, v]}} ->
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
  defp explore(dir, inv, code, timeout) do
    dst = Path.join(dir, "diagnose-#{System.unique_integer([:positive])}")
    File.mkdir!(dst)

    for path <- Path.wildcard(Path.join(dir, "*.tla")) do
      File.cp!(path, Path.join(dst, Path.basename(path)))
    end

    file = Path.join(dst, "MC.tla")
    text = File.read!(file)
    cfg = File.read!(Path.join(dir, "MC.cfg"))
    lines = String.split(cfg, "\n")

    if "INIT Init" in lines and "NEXT Next" in lines and "VIEW view" in lines and
         "  #{inv}" in lines and "  GlaTerminalProbe" in lines do
      File.write!(file, Regex.replace(~r/^=+\s*\z/m, text, fn _ -> code <> "\n====\n" end))

      cfg =
        lines
        |> List.delete("  #{inv}")
        |> Enum.join("\n")
        |> String.replace("INIT Init\n", "INIT GlaDiagInit\n")
        |> String.replace("NEXT Next\n", "NEXT GlaDiagNext\n")
        |> String.replace("VIEW view\n", "VIEW GlaDiagView\n")
        |> String.replace("CHECK_DEADLOCK TRUE", "CHECK_DEADLOCK FALSE")
        |> String.replace("  GlaTerminalProbe\n", "  GlaDiagProbe\n")

      File.write!(Path.join(dst, "MC.cfg"), cfg)

      with {:finished, raw} <- TLC.run(dst, workers: 1, timeout: timeout),
           %{outcome: :no_error, terminals: [_ | _] = ends} <- Output.parse(raw),
           false <- String.contains?(raw, ~w(GLA_CALL_CUT GLA_TIMER_CUT GLA_ETS_BATCH)) do
        {:ok, ends}
      else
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
  defp arrivals(graph, result, scenario, inv) do
    events = Map.new(graph.events, &{&1.id, &1})

    by_mailbox =
      for {i, j, kind} <- graph.edges,
          kind in [:message, :cast],
          e = events[j],
          do: {e.proc, i, e.input}

    candidate =
      by_mailbox
      |> Enum.group_by(&elem(&1, 0))
      |> Enum.sort()
      |> Enum.find_value(fn {q, entries} ->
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

    with {q, original, swaps, messages} <- candidate,
         code = mail_instrument(inv, [original | swaps], q, messages),
         {:ok, ends} <- explore(result.dir, inv, code, scenario.timeout) do
      passes = for [order, false, _] <- ends, do: order

      cond do
        not Enum.any?(ends, &match?([^original, true, _], &1)) ->
          {:error, "original failure did not recur"}

        original in passes ->
          {:error, "the same arrival order also passes"}

        passes == [] ->
          {:error, "no passing adjacent reversal was found"}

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
    else
      nil -> {:error, "no comparable reads and writes or independent message arrivals"}
      other -> other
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
        "idx = #{id} -> msg = #{code}"
      end)

    """
    #{initial(inv, orders)}
    GlaDiagMail(idx,msg) == CASE #{matches}
                               [] OTHER -> FALSE
    GlaDiagNext ==
      /\\ Next
      /\\ gla_diag_failed' = (gla_diag_failed \\/ ~#{inv}')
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
    #{probe()}
    """
  end

  defp initial(inv, orders) do
    plans = Enum.map_join(orders, ", ", fn order -> "<<#{Enum.join(order, ", ")}>>" end)

    """
    VARIABLES gla_diag_order, gla_diag_values, gla_diag_failed
    GlaDiagView == <<view, gla_diag_order, gla_diag_values, gla_diag_failed>>
    GlaDiagInit == /\\ Init
                   /\\ gla_diag_order \\in {#{plans}}
                   /\\ gla_diag_values = <<>>
                   /\\ gla_diag_failed = ~#{inv}
    """
  end

  defp probe do
    """
    GlaDiagProbe ==
      (SuccessTerminal /\\ Len(gla_diag_values) = Len(gla_diag_order)) =>
        PrintT(<<"GLA_TERMINAL", <<gla_diag_order, gla_diag_failed, gla_diag_values>>>>)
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
              ~s|msg.req = TTup(<<TAtom("#{op.tag}"), val>>)|

            {:read, k} ->
              ~s|msg.req = TTup(<<TAtom("get"), #{k}>>) /\\ ans = old.m[#{k}] /\\ old = val|

            {:write, k} ->
              [
                "#{k} \\in DOMAIN old.m",
                ~s|msg.req = TTup(<<TAtom("put"), #{k}, val.m[#{k}]>>)|,
                "val = TMap([old.m EXCEPT ![#{k}] = val.m[#{k}]])"
              ]
              |> Enum.join(" /\\ ")
          end

        """
        idx = #{op.id} -> /\\ msg.from = #{op.from}
                           /\\ event.loc = #{Compiler.str(op.loc)}
                           /\\ #{req}
        """
        |> String.trim_trailing()
      end)

    srv = hd(ops).server

    """
    #{initial(inv, orders)}
    GlaDiagMatch(idx, event, msg, old, val, ans) ==
      CASE #{matches}
           [] OTHER -> FALSE
    GlaDiagNext ==
      /\\ Next
      /\\ gla_diag_failed' = (gla_diag_failed \\/ ~#{inv}')
      /\\ IF last'.act = "recv"
          THEN /\\ Len(gla_diag_values) < Len(gla_diag_order)
               /\\ last'.p = #{srv} /\\ last'.in.k = "call"
               /\\ last'.out[1] = "ret" /\\ IsTup(last'.out[2], 3)
               /\\ Elem(last'.out[2], 1) = TAtom("reply")
               /\\ GlaDiagMatch(gla_diag_order[Len(gla_diag_values)+1], last', last'.in,
                                st[#{srv}], st'[#{srv}], Elem(last'.out[2], 2))
               /\\ gla_diag_values' = Append(gla_diag_values, st'[#{srv}])
          ELSE UNCHANGED gla_diag_values
      /\\ UNCHANGED gla_diag_order
    #{probe()}
    """
  end

  defp explain(ops, ends, property) do
    original = Enum.map(ops, & &1.id)
    passes = for [order, false, value] <- ends, do: {order, value}
    key = hd(ops).key

    failures =
      for [^original, true, values] <- ends, do: Enum.map(values, &cell(&1, key))

    cond do
      Enum.map(ops, & &1.value) not in failures ->
        {:error, "the original failure did not recur"}

      Enum.any?(passes, fn {o, _} -> o == original end) ->
        {:error, "the same call order also passes"}

      passes == [] ->
        {:error, "no passing order of these operations was found"}

      true ->
        {passing, value} = Enum.min_by(passes, fn {o, v} -> {length(inversions(o)), o, v} end)

        {:ok,
         %{
           property: property,
           operations: Enum.map(ops, &Map.update!(&1, :value, fn v -> Value.term(v) end)),
           passing: passing,
           values: Enum.map(value, &Value.term(cell(&1, key))),
           changed: inversions(passing),
           slice: slice(passes, ops)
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
