defmodule GlaPlus.Operation.Reason do
  @moduledoc false
  # What the reason of a counterexample of a law of operations says beside the
  # function: the operation, what it left or where it went, and the steps.
  # The model prints what the view had in the state in which the law is false
  # (GLA_MARKED); the steps are looked up in the trace.

  alias GlaPlus.Operation
  alias GlaPlus.TLC.{Output, Value}

  @spec text(tuple(), Output.t()) :: String.t()
  def text({_kind, Operation, :released, [names, allow, keep]}, out) do
    with [left | _] <- marked(out) do
      rows =
        for {:rec, %{"t" => [{:rec, %{"p" => process}}, name, {:rec, %{"a" => kind}}, what]}} <-
              items(left),
            operation = Value.to_elixir(name),
            Operation.named?(operation, names),
            not Operation.allowed?(operation, String.to_atom(kind), allow),
            do:
              "operation #{Value.term(name)} of #{Value.pid(process)}" <>
                over(out.trace, process, name) <> left_text(out.trace, process, kind, what)

      case {rows, keep} do
        {[], _} ->
          ""

        {rows, nil} ->
          ": " <> Enum.join(rows, "; ")

        {rows, {m, f}} ->
          ": #{Enum.join(rows, "; ")} (all that #{inspect(m)}.#{f}/1 does not return is one too many)"
      end
    else
      _ -> ""
    end
  end

  def text({_kind, Operation, :routed, [_owners, names, confirmed]}, out) do
    with [_left, stale] <- marked(out) do
      rows =
        for {:rec,
             %{"t" => [{:rec, %{"p" => process}}, name, {:rec, %{"p" => owner}}, fate, other]}} =
              row <- items(stale),
            Operation.named?(Value.to_elixir(name), names),
            confirmed == :retired or Value.to_elixir(other),
            do:
              stale_text(
                out.trace,
                row,
                process,
                name,
                owner,
                Value.to_elixir(fate),
                Value.to_elixir(other)
              )

      if rows == [], do: "", else: ": " <> Enum.join(rows, "; ")
    else
      _ -> ""
    end
  end

  def text(_prop, _out), do: ""

  # (two workers can each find a state in which the law is false: the one of
  # the trace has the same operations)
  defp marked(%{trace: []}), do: nil

  defp marked(out) do
    ops = List.last(out.trace).vars["gla_ops"]

    Enum.find_value(Output.printed(out.raw, "GLA_MARKED"), fn {[seen | rest], _text} ->
      if seen == ops, do: rest
    end)
  end

  defp items({:rec, %{"l" => items}}), do: items

  defp entries(state, process), do: Value.get(state.vars["gla_ops"], process) || []

  defp over(trace, process, name) do
    done? = fn state ->
      Enum.any?(
        entries(state, process),
        &(Value.get(&1, "gla_name") == name and Value.get(&1, "gla_to") != -1)
      )
    end

    case Enum.find(trace, done?) do
      nil -> " is over"
      state -> " is over (step #{state.n - 1})"
    end
  end

  # (an equal message can be there too that is none of the operation's: the
  # one of a timer has the reference of its timer beside it)
  defp left_text(trace, process, "messages", what) do
    mailbox = fn state -> Value.get(state.vars["mbox"], process) || [] end
    equal = trace |> List.last() |> mailbox.() |> Enum.filter(&message?(&1, what))
    timed = Enum.find(equal, &match?([^process, _], Value.get(&1, "gla_tm")))
    one = if refs(what) == [], do: timed || List.first(equal), else: List.first(equal)
    arrived = since(trace, &(one in mailbox.(&1)))

    asked =
      for [^process, n] <- refs(what),
          step = first(trace, &(counter(&1, process) > n)),
          do: step

    timer =
      with true <- one == timed,
           [_, n] <- Value.get(one, "gla_tm"),
           do: " (its timer was started in #{step(first(trace, &(counter(&1, process) > n)))})",
           else: (_ -> "")

    " and left the message #{short(what)} in its mailbox, which arrived in #{step(arrived)}" <>
      case asked do
        [made | _] -> " (its reference was made in #{step(made)})"
        [] -> timer
      end
  end

  defp left_text(trace, process, kind, {:rec, %{"r" => [_, n]}} = what) do
    one = %{"monitors" => "monitor", "aliases" => "alias", "timers" => "timer"}[kind]

    " and left the #{one} #{short(what)}, made in #{step(first(trace, &(counter(&1, process) > n)))}"
  end

  defp left_text(trace, process, "tables", what) do
    has = fn state ->
      case Value.get(Value.get(state.vars["heap"], process), "tabs") do
        {:fun, pairs} -> List.keymember?(pairs, what, 0)
        _ -> false
      end
    end

    " and left the table #{short(what)}, created in #{step(since(trace, has))}"
  end

  defp left_text(trace, process, kind, what) do
    made? = fn state ->
      Enum.any?(entries(state, process), fn entry ->
        {:set, made} = Value.get(entry, "gla_made")

        Enum.any?(made, fn
          [^kind, [name, _pid]] -> name == what
          [^kind, other] -> {:rec, %{"p" => other}} == what
          _ -> false
        end)
      end)
    end

    {one, how} =
      case kind do
        "links" -> {"link to", "made"}
        "processes" -> {"process", "started"}
        "names" -> {"name", "registered"}
      end

    " and left the #{one} #{short(what)}, #{how} in #{step(since(trace, made?))}"
  end

  defp stale_text(trace, row, process, name, owner, fate, other) do
    {:rec, %{"t" => [_, _, _, _, _]}} = row

    hit? = fn state ->
      {:set, seen} = state.vars["gla_stale"]
      Enum.any?(seen, &match?([^process, ^name, ^owner | _], &1))
    end

    {before, _} = Enum.split_while(trace, &(not hit?.(&1)))

    began =
      since(before, fn state ->
        Enum.any?(
          Value.get(state.vars["gla_routes"], process) || [],
          &(Value.get(&1, "gla_name") == name)
        )
      end)

    "operation #{Value.term(name)} of #{Value.pid(process)} began in #{step(began)}, when #{Value.pid(owner)} was no longer the owner (#{if other, do: "another process was", else: "nobody was"}), and went to it in #{step(first(trace, hit?))}: " <>
      if(fate == :taken,
        do: "it is alive and got the message",
        else: "it is dead and the message is lost"
      )
  end

  # The step to the first state in which it is so; to the first of the last
  # states in a row.
  defp first(trace, so?) do
    with %{n: n} <- Enum.find(trace, so?), do: n - 1
  end

  defp since(trace, so?) do
    case trace |> Enum.reverse() |> Enum.take_while(so?) |> List.last() do
      nil -> nil
      %{n: n} -> n - 1
    end
  end

  defp step(nil), do: "an earlier step"
  defp step(0), do: "the initial state"
  defp step(n), do: "step #{n}"

  defp counter(state, process), do: Value.get(state.vars["refc"], process) || 0

  # (as the kernel's AsTerm has a message)
  defp message?({:rec, %{"k" => "info", "msg" => msg}}, what), do: msg == what

  defp message?(
         {:rec, %{"k" => "reply", "ref" => ref, "val" => val}},
         {:rec, %{"t" => [tag, val]}}
       ),
       do: ref in refs(tag)

  defp message?({:rec, %{"req" => req}}, what), do: refs(req) == refs(what)
  defp message?(_, _), do: false

  defp refs({:rec, %{"r" => ref}}), do: [ref]
  defp refs({:rec, map}), do: map |> Map.values() |> Enum.flat_map(&refs/1)
  defp refs({:fun, pairs}), do: Enum.flat_map(pairs, fn {k, v} -> refs(k) ++ refs(v) end)
  defp refs(list) when is_list(list), do: Enum.flat_map(list, &refs/1)
  defp refs(_), do: []

  defp short(value) do
    text = Value.term(value)
    if String.length(text) > 120, do: String.slice(text, 0, 120) <> "…", else: text
  end
end
