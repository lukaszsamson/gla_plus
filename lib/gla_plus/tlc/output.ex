defmodule GlaPlus.TLC.Output do
  @moduledoc """
  Turns TLC's console output into data: what stopped the run, the error
  trace, the terminal observations printed by the probe, and statistics.
  """

  alias GlaPlus.TLC.Value

  defstruct outcome: nil, trace: [], loop: nil, terminals: [], stats: %{}, raw: "", entry: nil

  @doc """
  `outcome` is one of `:no_error`, `{:invariant, name}`, `:deadlock`,
  `{:property, name}`, `{:assert, message}` or `{:error, message}`.

  `loop` says how the trace of a temporal property goes on for ever: `{:back,
  n}`, from the last state back to the state n, `:stuttering`, nothing
  changes after the last state, or `nil`.

  `entry` is not of TLC: the entry of `eventually:` or `leads_to:` that the
  check already knows to be violated, `{index, output}`, or `nil`.
  """
  def parse(raw) do
    %__MODULE__{
      outcome: outcome(raw),
      trace: trace(raw),
      loop: loop(raw),
      terminals: terminals(raw),
      stats: stats(raw),
      raw: raw
    }
  end

  @doc false
  def outcome(raw) do
    cond do
      Regex.match?(~r/^(?:Error:|.*Exception in thread).*StackOverflowError/m, raw) ->
        {:error, "TLC ran out of stack while evaluating an expression"}

      m = Regex.run(~r/^Error: Invariant (\S+) is violated/m, raw) ->
        {:invariant, Enum.at(m, 1)}

      m =
          Regex.run(
            ~r/^Error: (?:Action|Temporal) propert(?:y|ies) (.*?)\s*(?:is|was|were) violated/m,
            raw
          ) ->
        # TLC names the formula's location, not the property.
        {:property, Enum.at(m, 1)}

      Regex.match?(~r/^Error: Deadlock reached/m, raw) ->
        :deadlock

      m = Regex.run(~r/^"GLA_OVERFLOW ([^"]*)"$/m, raw) ->
        {:bound, Enum.at(m, 1)}

      m = Regex.run(~r/^"(GLA_UNSUPPORTED[^"]*)"$/m, raw) ->
        {:assert, Value.decode_string(Enum.at(m, 1))}

      m = Regex.run(~r/^Lexical error[^\n]*/m, raw) ->
        {:error, hd(m)}

      raw =~ "Model checking completed. No error has been found." ->
        :no_error

      # (simulation mode says nothing like that: it has done its runs and
      # ends, with no "Error:" line)
      Regex.match?(~r/^Running Random Simulation/m, raw) and
        Regex.match?(~r/^Finished in /m, raw) and not Regex.match?(~r/^Error:/m, raw) ->
        :no_error

      true ->
        message =
          case Regex.run(~r/(?:Error:|\*\*\* Errors?:)[\s\S]{0,600}/u, raw) do
            [m] -> String.trim(m)
            _ -> raw |> String.split("\n") |> Enum.take(-15) |> Enum.join("\n")
          end

        {:error, message}
    end
  end

  # The line after the last state of such a trace: "Back to state 2: <Next
  # line ...>", or "State 5: Stuttering".
  defp loop(raw) do
    case Regex.run(~r/^(?:Back to state (\d+)|State \d+: Stuttering)/m, raw) do
      [_, n] -> {:back, String.to_integer(n)}
      [_] -> :stuttering
      nil -> nil
    end
  end

  @state ~r/^State (\d+): <?([^\n>]*)>?\n((?:(?!^State \d+:)(?!^\s*$).*\n?)*)/m

  # "State 3: <Run(a) line 1, col 2 to ... of module GlaKernel>" followed by
  # "/\ var = value" lines; a value may continue on the following lines.
  defp trace(raw) do
    # (a worker goes on while the trace is printed -- in simulation mode
    # even with one worker -- and what a probe prints the first time can
    # land between its lines)
    raw =
      String.replace(raw, ~r/^"GLA_(?:SUCCESS_REACHED|TIMER_CUT|ETS_BATCH|CALL_CUT)"\r?\n/m, "")

    @state
    |> Regex.scan(raw)
    |> Enum.map(fn [_, n, action, body] ->
      vars =
        ~r/^\/\\ (\w+) = ((?:(?!^\/\\ ).*\n?)*)/m
        |> Regex.scan(body)
        |> Map.new(fn [_, name, value] -> {name, Value.parse(value)} end)

      state = %{
        n: String.to_integer(n),
        action: action |> String.split(" line") |> hd(),
        vars: vars
      }

      case vars["last"] do
        {:rec, %{"loc" => ["gla_ets", loc, op, table, key]} = last} ->
          state = put_in(state.vars["last"], {:rec, %{last | "loc" => loc}})
          Map.put(state, :ets, {op, table, key})

        _ ->
          state
      end
    end)
  end

  @doc """
  The states of the trace as TLC wrote them: `{n, text}`, the text being
  the conjunction of the variables' values, which TLC reads again.
  """
  def state_texts(raw) do
    for [_, n, _action, "/\\ " <> _ = body] <- Regex.scan(@state, raw),
        do: {String.to_integer(n), body}
  end

  # Lines printed by GlaTerminalProbe: <<"GLA_TERMINAL", obs>>, maybe wrapped.
  defp terminals(raw), do: raw |> printed("GLA_TERMINAL") |> Enum.map(&elem(&1, 0))

  @doc """
  What the model printed with `PrintT(<<tag, value>>)`: the values, each
  once, as `{parsed, text}` (the text is TLA+ that TLC reads again).
  """
  def printed(raw, tag) do
    ~r/^<<\s*"#{tag}",/m
    |> Regex.split(raw)
    |> tl()
    |> Enum.map(fn chunk ->
      text = balanced(chunk, 1, "")

      value =
        case Value.parse("<<" <> text) do
          [obs] -> obs
          other -> other
        end

      {value, text |> String.trim() |> String.replace_suffix(">>", "") |> String.trim()}
    end)
    |> Enum.uniq_by(&elem(&1, 0))
  end

  # Text up to the ">>" that closes the opening "<<".
  defp balanced("<<" <> rest, depth, acc), do: balanced(rest, depth + 1, acc <> "<<")
  defp balanced(">>" <> _rest, 1, acc), do: acc <> ">>"
  defp balanced(">>" <> rest, depth, acc), do: balanced(rest, depth - 1, acc <> ">>")

  # (a string is passed over whole: an atom may be named ">>")
  defp balanced("\"" <> rest, depth, acc) do
    {string, rest} = quoted(rest, "\"")
    balanced(rest, depth, acc <> string)
  end

  defp balanced(<<c::utf8, rest::binary>>, depth, acc),
    do: balanced(rest, depth, acc <> <<c::utf8>>)

  defp balanced("", _depth, acc), do: acc <> ">>"

  # The rest of a string whose opening quote has been read, and what
  # follows it.
  defp quoted("\\" <> <<c::utf8, rest::binary>>, acc),
    do: quoted(rest, acc <> "\\" <> <<c::utf8>>)

  defp quoted("\"" <> rest, acc), do: {acc <> "\"", rest}
  defp quoted(<<c::utf8, rest::binary>>, acc), do: quoted(rest, acc <> <<c::utf8>>)
  defp quoted("", acc), do: {acc, ""}

  defp stats(raw) do
    counts =
      case Regex.run(~r/(\d+) states generated, (\d+) distinct states found/, raw) do
        [_, g, d] -> %{generated: String.to_integer(g), distinct: String.to_integer(d)}
        _ -> %{}
      end

    counts =
      case Regex.run(~r/depth of the complete state graph search is (\d+)/, raw) do
        [_, d] -> Map.put(counts, :depth, String.to_integer(d))
        _ -> counts
      end

    # simulation mode: "Progress: N states checked." now and then, the
    # last one when it ends
    case Regex.scan(~r/^Progress: ([\d,]+) states checked/m, raw) do
      [] ->
        counts

      found ->
        n = found |> List.last() |> Enum.at(1) |> String.replace(",", "")
        Map.put(counts, :checked, String.to_integer(n))
    end
  end
end
