defmodule GlaPlus.Check do
  @moduledoc """
  Runs a scenario end to end: compile, emit, model check, classify.

  A result is one of

    * `:counterexample` a schedule that violates a property
    * `:pass`           exhaustive for this scenario and these bounds, and
                        the successful terminal state is reachable
    * `:unsupported`    reachable code that cannot be translated
    * `:inconclusive`   a bound was exceeded, TLC timed out or failed, or
                        the pass would have been vacuous
  """

  alias GlaPlus.{Emit, Loader, RunDir, Scenario, TLC}
  alias GlaPlus.TLC.{Output, Value}

  defstruct kind: nil,
            property: nil,
            reason: nil,
            trace: [],
            terminals: nil,
            # false when the run was cut short somewhere without that being
            # an error: what lies beyond was not explored
            exhaustive: true,
            limits: [],
            stats: %{},
            diagnostics: [],
            assumptions: [],
            dir: nil

  @typedoc """
  The result of a check.

    * `kind` - `:pass`, `:counterexample`, `:unsupported` (a run reached
      something the model does not have) or `:inconclusive` (a bound or a
      time limit was exceeded, or a pass would have been vacuous)
    * `property` - for a counterexample, the invariant or property
    * `reason` - for the other two, why
    * `trace` - the steps of the counterexample: `%{n, proc, text, loc}`
    * `terminals` - with `observe: true`, what the finished runs ended with
    * `exhaustive` - `false` when the run was cut short somewhere without
      that being an error: what lies beyond was not explored
    * `assumptions` - what the model assumed about the code it ran
    * `stats` - states, depth and times
    * `dir` - the run's directory under `_gla/runs`
  """
  @type t :: %__MODULE__{
          kind: :pass | :counterexample | :unsupported | :inconclusive | nil,
          property: String.t() | nil,
          reason: String.t() | nil,
          trace: [map()] | nil,
          terminals: [term()] | nil,
          exhaustive: boolean(),
          limits: [term()],
          stats: map(),
          diagnostics: [map()],
          assumptions: [String.t()],
          dir: Path.t() | nil
        }

  @generic [
    "GlaNoHalt",
    "NoCrash",
    "NoWaitCycle",
    "GlaTerminalProbe",
    "GlaTimerProbe",
    "GlaSuccessProbe"
  ]

  defp generic(scenario) do
    @generic -- (scenario.skip_generic ++ if(scenario.allow_crash, do: ["NoCrash"], else: []))
  end

  @spec run(Scenario.t() | map()) :: t()
  def run(scenario) do
    started = System.monotonic_time(:millisecond)
    scenario = Scenario.new(scenario)
    result = run_scenario(scenario)
    log_timing(scenario, result, System.monotonic_time(:millisecond) - started)
    result
  end

  # GLA_TIMING=FILE: one line per check (name, kind, whole time,
  # translation, TLC, runs of TLC, all in ms), to see where a suite's
  # time goes.
  defp log_timing(scenario, result, wall) do
    if path = System.get_env("GLA_TIMING") do
      stats = result.stats

      line =
        Enum.join(
          [
            scenario.name,
            result.kind,
            wall,
            stats[:translate_ms] || 0,
            stats[:tlc_ms] || 0,
            length(stats[:tlc_runs] || [])
          ],
          ","
        )

      File.write!(path, line <> "\n", [:append])
    end
  end

  defp run_scenario(scenario) do
    compiled_mods =
      Enum.flat_map(scenario.files, &Loader.compile_file/1) |> Enum.map(&elem(&1, 0))

    stub_mods = for {_original, {mod, _fun}} <- scenario.stubs, do: mod

    scenario = %{
      scenario
      | modules: Enum.uniq(scenario.modules ++ compiled_mods ++ stub_mods)
    }

    t0 = System.monotonic_time(:millisecond)

    case unreadable(scenario) do
      nil -> translated(scenario, t0)
      reason -> %__MODULE__{kind: :unsupported, exhaustive: false, reason: reason, stats: %{}}
    end
  end

  # A module the scenario names whose compiled code cannot be read. Said
  # before anything is translated: otherwise the first call into it is
  # reported, as a function that "is not defined".
  defp unreadable(scenario) do
    named =
      scenario.modules ++
        for({_, {mod, _}} <- scenario.servers ++ scenario.statems, do: mod) ++
        for {_, {mod, _, _}} <- scenario.clients, do: mod

    Enum.find_value(Enum.uniq(named), fn mod ->
      cond do
        not is_atom(mod) or Loader.beam(mod, scenario.ebin) != :error ->
          nil

        Code.ensure_loaded?(mod) ->
          "#{inspect(mod)} is loaded, but there is no compiled file of it to read (a module defined in a test file, in a script or in IEx is compiled in memory). Put it into a file that the project compiles (lib/, or test/support with elixirc_paths), or name its source file in the scenario's files:"

        true ->
          "#{inspect(mod)} is not available: no such module on the code path or in the scenario's ebin: directories"
      end
    end)
  end

  defp translated(scenario, t0) do
    case translate(scenario) do
      {:ok, {code, compiled}} ->
        check(scenario, code, compiled, System.monotonic_time(:millisecond) - t0)

      :timeout ->
        %__MODULE__{
          kind: :inconclusive,
          exhaustive: false,
          reason:
            "the translation to TLA+ did not finish in #{scenario.translate_timeout} s (TLC was not started; translate_timeout: sets the limit)",
          stats: %{translate_ms: System.monotonic_time(:millisecond) - t0}
        }
    end
  end

  # The translation in a process of its own, so that it can be given up.
  defp translate(scenario) do
    parent = self()
    ref = make_ref()

    {pid, mon} =
      spawn_monitor(fn ->
        answer =
          try do
            {:ok, Emit.code(scenario)}
          catch
            kind, e -> {:raise, kind, e, __STACKTRACE__}
          end

        send(parent, {ref, answer})
      end)

    receive do
      {^ref, answer} ->
        Process.demonitor(mon, [:flush])

        case answer do
          {:raise, kind, e, stack} -> :erlang.raise(kind, e, stack)
          ok -> ok
        end

      {:DOWN, ^mon, _, _, reason} ->
        exit(reason)
    after
      scenario.translate_timeout * 1000 ->
        Process.demonitor(mon, [:flush])
        Process.exit(pid, :kill)
        :timeout
    end
  end

  defp check(scenario, code, compiled, translate_ms) do
    # With deferred replies a wait-for cycle is not necessarily a deadlock.
    scenario =
      if compiled.deferred_reply,
        do: %{scenario | skip_generic: Enum.uniq(["NoWaitCycle" | scenario.skip_generic])},
        else: scenario

    names =
      Keyword.keys(scenario.servers) ++
        Keyword.keys(scenario.statems) ++
        Keyword.keys(scenario.clients) ++ Emit.spares(scenario, compiled)

    constants = Enum.map(names, &{&1, &1}) ++ RunDir.bound_constants()

    extends = if scenario.props, do: Path.basename(scenario.props, ".tla"), else: "GlaKernel"

    dir =
      RunDir.prepare(
        scenario.name,
        tla_files(scenario),
        %{
          "GlaCode.tla" => code,
          "MC.tla" => RunDir.root(extends, scenario.observe, scenario.bounds),
          "MC.cfg" =>
            RunDir.cfg(constants, generic(scenario) ++ scenario.invariants, scenario.properties),
          "outcomes.cfg" => RunDir.cfg(constants, generic(scenario)),
          "probe.cfg" => RunDir.cfg(constants, ["GlaNotSuccess"])
        }
      )

    result = %__MODULE__{dir: dir, assumptions: assumptions(scenario, compiled)}
    Process.put(:gla_tlc_runs, [])
    result = classify(result, tlc(dir, "MC.cfg", scenario), compiled, dir, scenario)

    result =
      if scenario.observe and result.kind == :counterexample,
        do: add_terminals(result, dir, scenario),
        else: result

    # where the time went: translating, and every run of TLC (reading the
    # module and exploring; TLC's own "states" line tells the two apart)
    runs = Enum.reverse(Process.delete(:gla_tlc_runs))

    result = %{
      result
      | stats:
          Map.merge(result.stats, %{
            translate_ms: translate_ms,
            tlc_ms: runs |> Enum.map(&elem(&1, 1)) |> Enum.sum(),
            tlc_runs: runs,
            code_bytes: byte_size(code)
          })
    }

    write_manifest(dir, scenario, compiled, result)
    result
  end

  # The property module and every other TLA+ module next to it (it may
  # EXTEND or INSTANCE them).
  defp tla_files(%{props: nil}), do: []

  defp tla_files(%{props: props}),
    do: Enum.uniq([props | Path.wildcard(Path.join(Path.dirname(props), "*.tla"))])

  defp tlc(dir, config, scenario) do
    t = System.monotonic_time(:millisecond)

    out =
      case TLC.run(dir, config: config, timeout: scenario.timeout, workers: scenario.workers) do
        {:finished, raw} -> Output.parse(raw)
        {:timeout, raw} -> %Output{outcome: :timeout, raw: raw}
      end

    Process.put(:gla_tlc_runs, [
      {Path.rootname(config), System.monotonic_time(:millisecond) - t}
      | Process.get(:gla_tlc_runs, [])
    ])

    out
  end

  defp classify(result, %Output{} = out, compiled, dir, scenario) do
    result = %{result | stats: out.stats}

    case out.outcome do
      {:invariant, "GlaNoHalt"} ->
        case List.last(out.trace).vars["halt"] do
          ["unsupported", text] when is_binary(text) ->
            %{result | kind: :unsupported, reason: text, trace: render(out.trace)}

          ["unsupported", -1] ->
            text =
              "an ETS table was used by a process that does not own it; set shared_ets: true in the scenario"

            %{result | kind: :unsupported, reason: text, trace: render(out.trace)}

          ["unsupported", -8] ->
            text =
              "process_info(pid, :links) or (pid, :trap_exit) of a process other than the caller"

            %{result | kind: :unsupported, reason: text, trace: render(out.trace)}

          ["unsupported", -9] ->
            text = "a bit operation (band, bor, bxor, bsl, bsr) on a negative integer"
            %{result | kind: :unsupported, reason: text, trace: render(out.trace)}

          ["unsupported", -10] ->
            text = "erlang:fun_info/2 for an item other than :arity"
            %{result | kind: :unsupported, reason: text, trace: render(out.trace)}

          ["unsupported", -3] ->
            text = "to_string of a term that is not a string, an atom or an integer"
            %{result | kind: :unsupported, reason: text, trace: render(out.trace)}

          ["unsupported", -5] ->
            text = "a negative integer as bytes in a binary"
            %{result | kind: :unsupported, reason: text, trace: render(out.trace)}

          ["unsupported", -6] ->
            text =
              "a String function with an argument the model does not handle: case mapping of text that is not ASCII, an empty pattern, a pattern that is not a binary, options"

            %{result | kind: :unsupported, reason: text, trace: render(out.trace)}

          ["unsupported", 0] ->
            text = "enumeration of a value that is not a list, a map, a MapSet or a range"
            %{result | kind: :unsupported, reason: text, trace: render(out.trace)}

          ["unsupported", -2] ->
            text = "a match specification uses a function that is not modelled"
            %{result | kind: :unsupported, reason: text, trace: render(out.trace)}

          ["unsupported", id] ->
            diag = Enum.find(compiled.diagnostics, &(&1.id == id))

            %{
              result
              | kind: :unsupported,
                reason: unsupported_text(diag),
                diagnostics: List.wrap(diag),
                trace: render(out.trace)
            }

          ["cutoff", "timers", fired] ->
            %{
              result
              | kind: :inconclusive,
                reason: timer_text(scenario, fired) <> " and a process is still waiting",
                trace: render(out.trace)
            }

          ["cutoff", "calls", n] ->
            %{
              result
              | kind: :inconclusive,
                reason:
                  "the budget of call timeouts (max_call_timeouts: #{n}) was used up and a call with a timeout is still waiting",
                trace: render(out.trace)
            }

          ["overflow", "spawn", who] ->
            %{
              result
              | kind: :inconclusive,
                reason:
                  "#{Value.pid(who)} starts a process and all #{Map.get(scenario.bounds, :max_spawns, 3)} spare processes (max_spawns) are used",
                trace: render(out.trace)
            }

          ["overflow", what, who] ->
            %{
              result
              | kind: :inconclusive,
                reason: "#{what} bound exceeded at #{Value.pid(who)}",
                trace: render(out.trace)
            }
        end

      {:invariant, name} ->
        %{result | kind: :counterexample, property: name, trace: render(out.trace)}

      {:property, where} ->
        %{
          result
          | kind: :counterexample,
            property: Enum.join(scenario.properties, ", "),
            reason: "violated at #{where}",
            trace: render(out.trace)
        }

      :deadlock ->
        %{
          result
          | kind: :counterexample,
            property: "Deadlock",
            reason: "processes are stuck without being finished",
            trace: render(out.trace)
        }

      {:bound, message} ->
        %{result | kind: :inconclusive, reason: message, trace: render(out.trace)}

      {:assert, message} ->
        %{result | kind: :unsupported, reason: message, trace: render(out.trace)}

      :timeout ->
        %{result | kind: :inconclusive, reason: "TLC did not finish within #{scenario.timeout} s"}

      {:error, message} ->
        %{result | kind: :inconclusive, reason: "TLC failed: " <> message}

      :no_error ->
        # A pass only counts if a successful run exists at all. The run
        # that checked the properties says when it has seen one
        # (GlaSuccessProbe); when it has not said so, a run of its own
        # looks for one.
        reached = String.contains?(out.raw, "GLA_SUCCESS_REACHED")

        probe =
          if reached,
            do: %Output{outcome: {:invariant, "GlaNotSuccess"}},
            else: tlc(dir, "probe.cfg", scenario)

        if probe.outcome == {:invariant, "GlaNotSuccess"} do
          cut = String.contains?(out.raw, "GLA_TIMER_CUT")
          batch = String.contains?(out.raw, "GLA_ETS_BATCH")
          calls = String.contains?(out.raw, "GLA_CALL_CUT")

          %{
            result
            | kind: :pass,
              terminals: if(scenario.observe, do: out.terminals),
              exhaustive: not cut and not batch and not calls,
              limits:
                if(cut,
                  do: [timer_text(scenario, scenario.bounds.max_timer_fires)],
                  else: []
                ) ++
                  if(batch,
                    do: [
                      "several uses of shared tables ran as one step (inside a closure a library function calls): what other processes could do between them was not explored"
                    ],
                    else: []
                  ) ++
                  if(calls,
                    do: [
                      "the budget of call timeouts (max_call_timeouts: #{scenario.bounds.max_call_timeouts}) was used up while a call with a timeout was waiting"
                    ],
                    else: []
                  )
          }
        else
          # The observations are still real; only "pass" is withheld.
          %{
            result
            | kind: :inconclusive,
              terminals: if(scenario.observe, do: out.terminals),
              reason:
                "vacuous: no run reaches a successful terminal state (probe: #{inspect(probe.outcome)})"
          }
        end
    end
  end

  defp timer_text(%{bounds: %{max_timer_fires: 0}}, _fired),
    do: "timers never fire in this scenario (max_timer_fires: 0), a timer was pending"

  defp timer_text(_scenario, fired),
    do: "the timer budget (max_timer_fires: #{fired}) was used up with a timer still pending"

  defp add_terminals(result, dir, scenario) do
    out = tlc(dir, "outcomes.cfg", scenario)
    if out.outcome == :no_error, do: %{result | terminals: out.terminals}, else: result
  end

  defp unsupported_text(nil), do: "unsupported code reached"

  defp unsupported_text(d),
    do:
      "#{d.what} at #{d.loc}" <>
        if(d.stack == [], do: "", else: " (in #{Enum.join(d.stack, " <- ")})")

  defp assumptions(scenario, compiled) do
    [
      "delivery: one mailbox per receiver, enqueue at send time (on-heap queues, one node); off_heap queues and distribution are not covered",
      "no crash injection: a process dies only by its own code or by an exit signal from another process of the scenario",
      "bounds: integers #{scenario.bounds.min_int}..#{scenario.bounds.max_int}, mailbox length #{scenario.bounds.max_mailbox}, #{Map.get(scenario.bounds, :max_stack, 16)} return frames per process, #{Map.get(scenario.bounds, :max_spawns, 3)} processes started during the run; exceeding one is inconclusive",
      "properties may observe committed server state, client results and completion only"
    ] ++
      if(scenario.clock == :quiet,
        do: [
          "clock: :quiet -- code takes no time: the clock moves only when no process can take a step and every timer that is due has been delivered"
        ],
        else: []
      ) ++
      Enum.map(scenario.timer_budgets, fn
        {:idle, 0} ->
          "the idle timeout a callback returns never fires (timer_budgets)"

        {:idle, n} ->
          "idle timeouts fire at most #{n} times in a run (timer_budgets)"

        {where, 0} ->
          "timers started at #{where} never fire (timer_budgets)"

        {where, n} ->
          "timers started at #{where} fire at most #{n} times in a run (timer_budgets)"
      end) ++ compiled.assumptions
  end

  # ------------------------------------------------------------------
  # Trace rendering: one line per action, from the `last` variable.

  defp render(trace) do
    trace
    |> Enum.zip([nil | trace])
    |> Enum.flat_map(fn
      {%{n: n, vars: %{"last" => {:rec, %{"act" => act} = last}} = vars}, prev}
      when act != "init" ->
        p = Value.pid(last["p"])

        text =
          [describe_in(act, last["in"]), describe_out(last["out"]), died(last, vars, prev)]
          |> Enum.reject(&(&1 == ""))
          |> Enum.join(", ")

        [%{n: n, proc: p, text: text, loc: last["loc"]}]

      _ ->
        []
    end)
  end

  defp message_term(%{"k" => "info", "msg" => msg}), do: msg
  defp message_term(%{"k" => "cast", "req" => req}), do: req
  defp message_term(%{"k" => "call", "req" => req}), do: req
  defp message_term(%{"val" => val}), do: val

  # A return value the kernel rejected (or a stop) ends the process; say so.
  defp died(%{"out" => ["exit", _]}, _vars, _prev), do: ""

  defp died(%{"p" => p}, vars, %{vars: prev}) do
    with {:rec, %{"alive" => false, "reason" => reason}} <- Value.get(vars["status"], p),
         {:rec, %{"alive" => true}} <- Value.get(prev["status"], p) do
      "EXITS with #{Value.term(reason)}"
    else
      _ -> ""
    end
  end

  defp died(_, _, _), do: ""

  # Terms in a trace line are cut to a readable length; the full values
  # are in the TLC output next to the model.
  defp short(value, max \\ 90) do
    text = Value.term(value)
    if String.length(text) > max, do: String.slice(text, 0, max) <> "…", else: text
  end

  defp describe_in("recv", {:rec, %{"k" => "call"} = m}),
    do: "handle_call(#{short(m["req"])}) from #{Value.pid(m["from"])}"

  defp describe_in("recv", {:rec, %{"k" => "cast"} = m}),
    do: "handle_cast(#{short(m["req"])})"

  defp describe_in("recv", {:rec, %{"k" => "info"} = m}),
    do: "handle_info(#{short(m["msg"])})"

  defp describe_in("recv", {:rec, %{"k" => "reply"} = m}),
    do: "handle_info(stray reply #{short(m["val"])})"

  defp describe_in("resume", {:rec, m}), do: "got reply #{short(m["val"])}"
  defp describe_in("down", _), do: "callee is dead"
  defp describe_in("started", {:rec, m}), do: "the start returned #{short(m["val"])}"

  defp describe_in("event", {:rec, %{"type" => type, "content" => content}}),
    do: "event #{short(type, 40)}: #{short(content)}"

  defp describe_in("receive", {:rec, m}), do: "receive takes #{short(message_term(m))}"
  defp describe_in("timeout", _), do: "receive times out"
  defp describe_in("killed", _), do: "killed by an exit signal"
  defp describe_in("bury", _), do: "is dead:"
  defp describe_in("fire", _), do: "timer:"
  defp describe_in("late", _), do: ""
  defp describe_in("reply", _), do: "next reply of the callback:"
  defp describe_in("stall", _), do: "nothing can run:"
  defp describe_in("tick", _), do: "time passes:"
  defp describe_in(_, _), do: ""

  defp describe_out(["ret", v]), do: "returns #{short(v)}"
  defp describe_out(["exit", r]), do: "EXITS with #{short(r)}"
  defp describe_out(["call", to, req]), do: "calls #{target(to)} with #{short(req)}"
  defp describe_out(["cast", to, req]), do: "casts #{short(req)} to #{target(to)}"
  defp describe_out(["send", to, msg]), do: "sends #{short(msg)} to #{target(to)}"
  defp describe_out(["reply", from, v]), do: "replies #{short(v)} to #{short(from)}"

  defp describe_out(["chose", v]), do: "chooses #{short(v)}"

  defp describe_out(["sys", op, args]),
    do: "#{op}(#{Enum.map_join(args, ", ", &short(&1, 40))})"

  defp describe_out(["spawn", who, how]) do
    "starts #{Value.pid(who)}" <>
      case Value.term(how) do
        ":link" -> ", linked"
        ":monitor" -> ", monitored"
        _ -> ""
      end
  end

  defp describe_out(["yield"]), do: "has used a table"
  defp describe_out(["time", n]), do: "it is #{n}"

  defp describe_out(["recv", after_]) do
    if Value.term(after_) == ":infinity",
      do: "waits in receive",
      else: "waits in receive (after #{short(after_)})"
  end

  defp describe_out(["signals", n]),
    do: "#{n} EXIT / DOWN message(s) delivered to linked and monitoring processes"

  defp describe_out(["timers", _n]), do: "the timer budget is used up and a timer is pending"

  defp describe_out(["calls", _n]),
    do: "the budget of call timeouts is used up and a call is waiting"

  defp describe_out(["timer", msg]), do: "receives #{short(msg)}"
  defp describe_out(["timer_cancelled", msg]), do: "#{short(msg)} cancelled in time"
  defp describe_out(["timer_late", msg]), do: "the cancel of #{short(msg)} came too late"

  defp describe_out(["down", reason]),
    do:
      "the DOWN message (#{short(reason)}) of a monitor of a process that was already gone arrives"

  defp describe_out(["alias_dropped"]),
    do: "a message sent through an alias that has ended is lost, it had not been received"

  defp describe_out(["timer_dropped", msg]), do: "#{short(msg)} dropped, the receiver is gone"

  defp describe_out(["unsupported", id]) when is_integer(id),
    do: "reaches unsupported code (##{id})"

  defp describe_out(_), do: ""

  defp target({:rec, %{"p" => p}}), do: Value.pid(p)
  defp target(other), do: Value.term(other)

  @doc "Human-readable report."
  @spec format(t()) :: String.t()
  def format(%__MODULE__{} = r) do
    head =
      case r.kind do
        :pass when r.exhaustive ->
          "PASS  (exhaustive for this scenario and these bounds)"

        :pass ->
          "PASS  (not exhaustive: #{Enum.join(r.limits, "; ")})"

        :counterexample ->
          "COUNTEREXAMPLE  #{r.property}" <> if(r.reason, do: ": #{r.reason}", else: "")

        :unsupported ->
          "UNSUPPORTED  #{r.reason}"

        :inconclusive ->
          "INCONCLUSIVE  #{r.reason}"
      end

    head =
      if Enum.any?(r.assumptions, &String.starts_with?(&1, "floats are exact fractions")),
        do:
          head <>
            "\n  with floats as exact fractions (floats: :fractions): not what the BEAM computes where a double is rounded",
        else: head

    width = r.trace |> Enum.map(&String.length(&1.proc)) |> Enum.max(fn -> 0 end)

    steps =
      Enum.map(r.trace, fn s ->
        "  #{String.pad_leading(to_string(s.n - 1), 3)} [#{String.pad_trailing(s.proc, width)}] #{s.text}" <>
          if(s.loc in [nil, ""], do: "", else: "    (#{s.loc})")
      end)

    tail =
      [
        r.terminals &&
          "terminal observations: " <> Enum.map_join(Enum.sort(r.terminals), ", ", &Value.plain/1),
        r.stats[:distinct] &&
          "states: #{r.stats[:generated]} generated, #{r.stats[:distinct]} distinct" <>
            if(r.stats[:depth], do: ", depth #{r.stats[:depth]}", else: ""),
        r.stats[:tlc_ms] &&
          "time: translation #{secs(r.stats[:translate_ms])}, TLC #{secs(r.stats[:tlc_ms])}#{runs_text(r.stats[:tlc_runs])} (generated module #{div(r.stats[:code_bytes], 1024)} KB)",
        r.dir && "model: #{Path.relative_to_cwd(r.dir)}"
      ]
      |> Enum.reject(&is_nil/1)

    Enum.join([head] ++ steps ++ tail, "\n")
  end

  # more than one run of TLC: what each was for
  defp runs_text(runs) when is_list(runs) and length(runs) > 1 do
    names = %{
      "MC" => "properties",
      "probe" => "is there a successful run",
      "outcomes" => "all outcomes"
    }

    " in #{length(runs)} runs (" <>
      Enum.map_join(runs, ", ", fn {c, ms} -> "#{names[c] || c} #{secs(ms)}" end) <> ")"
  end

  defp runs_text(_), do: ""

  defp secs(ms), do: "#{:erlang.float_to_binary(ms / 1000, decimals: 1)} s"

  defp write_manifest(dir, scenario, compiled, result) do
    sha = fn path -> :crypto.hash(:sha256, File.read!(path)) |> Base.encode16(case: :lower) end

    manifest = %{
      scenario: scenario.name,
      result: Atom.to_string(result.kind),
      property: result.property || :null,
      reason: result.reason || :null,
      inputs: Map.new(scenario.files ++ List.wrap(scenario.props), &{&1, sha.(&1)}),
      # digests of the BEAM code that was actually translated
      modules: Map.new(scenario.modules, &{inspect(&1), Loader.beam_digest(&1, scenario.ebin)}),
      bounds: Map.new(scenario.bounds, fn {k, v} -> {Atom.to_string(k), v} end),
      assumptions: result.assumptions,
      unsupported_sites:
        Enum.map(compiled.diagnostics, &%{id: &1.id, what: &1.what, loc: &1.loc}),
      stats:
        Map.new(result.stats, fn
          {:tlc_runs, runs} ->
            {"tlc_runs", Enum.map(runs, fn {c, ms} -> %{config: c, ms: ms} end)}

          {k, v} ->
            {Atom.to_string(k), v}
        end),
      exhaustive: result.exhaustive,
      toolchain: %{
        elixir: System.version(),
        otp: System.otp_release(),
        java: TLC.java_version(TLC.java!()),
        tla2tools_sha256: TLC.jar_sha256(),
        tla2tools_pinned: TLC.jar_sha256() == TLC.pinned_sha256()
      }
    }

    File.write!(Path.join(dir, "manifest.json"), :json.encode(manifest))
  end
end
