defmodule GlaPlus.Check do
  @moduledoc """
  Runs a scenario end to end: compile, emit, model check, classify.

  A result is one of

    * `:counterexample` a schedule that violates a property
    * `:pass`           every explored schedule of this scenario, within
                        its bounds, satisfies the properties, and a
                        successful terminal state is reachable;
                        `exhaustive` is `false` when the exploration was
                        cut short (see `limits`)
    * `:unsupported`    reachable code that cannot be translated
    * `:inconclusive`   a bound was exceeded, TLC timed out or failed, or
                        the pass would have been vacuous
    * `:no_violation_found` a random search (`search: {:random, ...}`) ran
                        its runs and none violated a property: not a pass,
                        always `exhaustive: false`
    * `:not_covered`    what would have been a pass, but
                        a law had nothing to check in any run
                        (`membership_consistent/4`, `bounded_concurrency/2`
                        and `waiters_released/2` of `GlaPlus.Laws`; the
                        reason begins with `vacuous:`), or an entry of
                        `cover:` or `cover_finally:` was reached in no
                        run: the properties hold, and not in the
                        situation the scenario is about
  """

  alias GlaPlus.{Compiler, Emit, Loader, RunDir, Scenario, TLC}
  alias GlaPlus.TLC.{FollowUp, Inputs, Output, Value}

  defstruct kind: nil,
            property: nil,
            # of a counterexample: which property it is of, see the type
            violated: nil,
            reason: nil,
            trace: [],
            return_stack: nil,
            # of a counterexample that is a run without an end: the step of
            # the trace the run goes back to after the last one
            loop: nil,
            terminals: nil,
            # why terminals is nil although the scenario asks for the ends
            terminals_reason: nil,
            # the observations are Elixir terms (an Elixir function made
            # them), not values of TLA+
            elixir_terminals: false,
            # Default for callers constructing a pass. run_checks/2 starts
            # with false until TLC finishes the search.
            exhaustive: true,
            # :exhaustive, or {:random, runs: n, depth: d, seed: s}: how the
            # runs were searched (a counterexample of a random search is a
            # real run all the same)
            search: :exhaustive,
            limits: [],
            stats: %{},
            diagnostics: [],
            assumptions: [],
            # an entry for each of cover: and cover_finally:, see the type
            cover: [],
            # of a counterexample of a scenario with nodes: the states of
            # the trace, for GlaPlus.Replay (packed: they are large)
            states: nil,
            dir: nil

  @typedoc """
  The result of a check.

    * `kind` - `:pass`, `:counterexample`, `:unsupported` (a run reached
      something the model does not have), `:inconclusive` (a bound or a
      time limit was exceeded, or a pass would have been vacuous) or
      `:no_violation_found` (a random search found nothing: not a pass)
      or `:not_covered` (it would have been a pass, but an entry of
      `cover:` or `cover_finally:`, or the first predicate of an entry of
      `leads_to:`, was reached in no run, or
      one of the laws `membership_consistent/4`, `bounded_concurrency/2` and
      `waiters_released/2` never had anything to check: not a pass)
    * `search` - `:exhaustive`, or `{:random, runs: n, depth: d, seed: s}`
      for a random search (TLC's simulation mode)
    * `property` - for a counterexample, the invariant or property
    * `violated` - for a counterexample, which property that is, as data
      (two laws of one function have one name): see `t:violated/0`
    * `reason` - for the others, why
    * `trace` - the steps of the counterexample: `%{n, proc, text, loc}`
    * `return_stack` - at a stack overflow, the bound, the process's
      position at the start of the last step and the pending returns
      at overflow, innermost first. With an older kernel, `at_overflow?`
      is false and only the frames before that step are available.
    * `loop` - for a counterexample of `eventually:` or `leads_to:` that is
      a run without an end: the `n` of the step the run goes back to after
      the last step of `trace`. The steps from that one to the last are
      repeated for ever. `nil` for every other result, also for a run that
      has ended or is stuck without the predicate being true (`reason` says
      which)
    * `terminals` - with `observe:` (or `checks: [:one_outcome]`), what
      the finished runs ended with; `elixir_terminals` says that they are
      Elixir terms (an Elixir function observed them), not TLA+ values
      (also when the counterexample is a deadlock: the ends of the runs
      that do finish). A list covers the runs explored within `limits`.
      An empty list means no such run finished. `nil` when the scenario
      does not ask for them or they are unknown. In the latter case,
      `terminals_reason` says why.
    * `terminals_reason` - why the ends that the scenario asks for are
      not known: the search that collects them did not get to its end (a
      time limit, a bound), or there was none (a random search, a check
      that stopped before). `nil` when they are, or are not asked for
    * `exhaustive` - `true` only after a complete search without cuts.
      A separate search for terminal observations after a violation
      does not complete the original search.
    * `limits` - what restricted the search, including any cuts in the
      search for terminal observations
    * `assumptions` - what the model assumed about the code it ran
    * `stats` - states, depth and times
    * `cover` - for each entry of `cover:` and then of `cover_finally:`,
      `%{name, at, status, config}`: `at` is `:any` (some state) or
      `:end` (some end of a run); `status` is `:reached` (a state of a
      run made the predicate true), `:not_reached` (no state of any run
      did: the search was exhaustive), `:not_reached_within_bounds` (no
      state of the runs explored did, and the exploration was cut by a
      bound, see `limits`), or `:not_known` (the search stopped before
      it was done, at a counterexample or a limit, or it was a random
      search: what its runs did not reach says nothing). `config` is the
      TLC config of its witness run (`cover_witness/3`)
    * `states` - for a counterexample of a scenario with `nodes:` or
      `async_signals: :all`, the states of the trace for
      `GlaPlus.Replay`, packed; not for reading
    * `dir` - the run's directory under `_gla/runs`, one of its own
      (`_gla/runs/NAME.OSPID-N`; `_gla/runs/NAME` is a link to the latest
      run of the name)
  """
  @type t :: %__MODULE__{
          kind:
            :pass
            | :counterexample
            | :unsupported
            | :inconclusive
            | :no_violation_found
            | :not_covered
            | :node_steps_apart
            | nil,
          property: String.t() | nil,
          violated: violated() | nil,
          reason: String.t() | nil,
          trace: [map()] | nil,
          return_stack:
            %{
              limit: non_neg_integer(),
              position: String.t() | nil,
              frames: [String.t()],
              at_overflow?: boolean()
            }
            | nil,
          loop: pos_integer() | nil,
          terminals: [term()] | nil,
          terminals_reason: String.t() | nil,
          elixir_terminals: boolean(),
          exhaustive: boolean(),
          search: :exhaustive | {:random, keyword()},
          limits: [term()],
          stats: map(),
          diagnostics: [map()],
          assumptions: [String.t()],
          cover: [cover()],
          states: binary() | nil,
          dir: Path.t() | nil
        }

  @typedoc """
  The property a counterexample is of.

    * `kind: :always | :finally` - an Elixir function of the view
      (`invariants:`, `finally:`): `index` is its place in
      `GlaPlus.Scenario.elixir_props/1` (from 1), `module`, `function` and
      `args` are the entry's own, and `finished` is what the view's
      `finished` is in the last state of the trace (`nil`: not known)
    * `kind: :eventually` - an entry of `eventually:`, with `index`,
      `module`, `function` and `args` as above
    * `kind: :leads_to` - an entry of `leads_to:`: `index`, `module`,
      `function` and `args` are its first predicate's, `to` is the second
      one, and `step` is the `n` of the state in which the first was true
      and after which the second never was (1: the start, which `trace` does
      not have)
    * `kind: :check` - an entry of `checks:` by its `name`
    * `kind: :one_outcome` - two runs end differently. By default the
      checker searches for a trace to another end than the first.
      With `one_outcome_trace: false`, `trace` is empty and `terminals`
      still contains all the observations.
    * `kind: :invariant` - an invariant of TLA+ by its `name`: one of the
      scenario's, one of an abstract specification, or one that every
      scenario has (`"NoCrash"`, `"NoWaitCycle"`)
    * `kind: :property` - a temporal property, or a refinement
    * `kind: :deadlock` - processes that wait for ever
  """
  @type violated ::
          %{
            kind: :always | :finally,
            index: pos_integer(),
            module: module(),
            function: atom(),
            args: [term()],
            finished: boolean() | nil
          }
          | %{
              kind: :eventually,
              index: pos_integer(),
              module: module(),
              function: atom(),
              args: [term()]
            }
          | %{
              kind: :leads_to,
              index: pos_integer(),
              module: module(),
              function: atom(),
              args: [term()],
              to: {module(), atom(), [term()]},
              step: pos_integer() | nil
            }
          | %{kind: :check, name: atom()}
          | %{kind: :one_outcome}
          | %{kind: :invariant, name: String.t()}
          | %{kind: :property}
          | %{kind: :deadlock}

  @typedoc "What a check says of an entry of `cover:` or `cover_finally:`."
  @type cover :: %{
          name: atom() | String.t(),
          at: :any | :end,
          status: :reached | :not_reached | :not_reached_within_bounds | :not_known,
          config: String.t()
        }

  @generic [
    "GlaNoHalt",
    "NoCrash",
    "NoWaitCycle",
    "GlaTerminalProbe",
    "GlaTimerProbe",
    "GlaSuccessProbe"
  ]

  # with node_steps: :together, the invariants that say in which run the
  # steps of a node cannot be taken together (see run/1)
  @steps_apart ["GlaNodeStepsOk", "GlaNodeLinksOk", "GlaDozeOk", "GlaFarOk"]

  defp generic(scenario) do
    # The other invariants supply evidence for the verdict, even when a
    # scenario asks to skip them. A halt can hide an unsupported branch.
    skip = Enum.filter(scenario.skip_generic, &(&1 in ["NoCrash", "NoWaitCycle"]))
    skip = if scenario.allow_crash, do: ["NoCrash" | skip], else: skip

    if Scenario.random?(scenario) do
      # Simulation does not collect observations from finished runs.
      ["GlaSimNormalize" | @generic -- ["GlaTerminalProbe" | skip]]
    else
      @generic -- skip
    end
  end

  @spec run(Scenario.t() | map()) :: t()
  def run(scenario), do: run(scenario, [])

  @doc """
  With `cache: true`, reuse the TLC output of a previous exhaustive pass.
  With `diagnose: true`, include shared ETS lookup keys in the raw TLC trace.
  With `one_outcome_trace: false`, report all observations and the same
  verdict for `:one_outcome` without a second search for an example trace.
  Leave this enabled for replay.
  """
  @spec run(Scenario.t() | map(), keyword()) :: t()
  def run(scenario, opts) do
    started = System.monotonic_time(:millisecond)
    scenario = scenario |> Scenario.new() |> Scenario.check_search!() |> with_seed()

    # node_steps: :together -- a run with a :global name or a link between
    # two nodes is none the steps of a node can be taken together in (the
    # invariants GlaNodeStepsOk and GlaNodeLinksOk say so), and so is one
    # in which a sleep begun before all others would have begun otherwise
    # later (GlaDozeOk): the check is done with them apart.
    result =
      run_steps(scenario, %{
        cache: opts[:cache] == true and scenario.search == :exhaustive,
        one_outcome_trace: opts[:one_outcome_trace] != false,
        # Custom TLA+ can inspect last.loc directly. Leave it alone there.
        trace_ets:
          opts[:diagnose] == true and scenario.shared_ets and is_nil(scenario.props) and
            scenario.properties == [] and scenario.refines == [] and
            :no_unexpected_messages not in scenario.checks
      })

    finish(scenario, result, System.monotonic_time(:millisecond) - started)
  end

  @doc """
  Check a list of scenarios in order. With `GLA_SHARE_TLC=1`, compatible
  consecutive groups of up to eight named scenarios can share initialization.
  Each search still has its own queue, fingerprints, timeout and trace.
  """
  @spec run_many([Scenario.t() | map()]) :: [t()]
  def run_many(scenarios) do
    scenarios
    |> Enum.chunk_every(8)
    |> Enum.flat_map(fn batch ->
      batch |> Enum.map(&Scenario.new/1) |> Inputs.groups() |> Enum.flat_map(&run_group/1)
    end)
  end

  defp run_group([single]), do: [run(single)]

  defp run_group(scenarios) do
    built =
      for scenario <- scenarios do
        :timer.tc(fn -> build(scenario, trace_ets: false) end)
      end

    models = Enum.map(built, &elem(&1, 1))
    results = Inputs.run(models, &run_input/1)

    Enum.zip_with([scenarios, built, results], fn [scenario, {build_us, _}, {check_us, result}] ->
      finish(scenario, result, div(build_us + check_us, 1000))
    end)
  end

  defp run_input(%__MODULE__{} = result), do: {0, result}

  defp run_input(model) do
    :timer.tc(fn -> check(model, %{cache: false, one_outcome_trace: true}) end)
  end

  defp finish(scenario, result, elapsed) do
    # (a result made before TLC ran says nothing of what was reached)
    result =
      if result.cover == [] and Scenario.covers(scenario) != [],
        do: %{result | cover: cover_entries(scenario, fn _i -> :not_known end)},
        else: result

    log_timing(scenario, result, elapsed)
    result
  end

  # A random search without a seed of its own gets one here; the result
  # says which, so that the same runs can be made again.
  defp with_seed(%{search: {:random, opts}} = scenario) do
    if opts[:seed],
      do: scenario,
      else: %{
        scenario
        | search: {:random, Keyword.put(opts, :seed, :rand.uniform(2_147_483_648) - 1)}
      }
  end

  defp with_seed(scenario), do: scenario

  # GLA_TIMING=FILE: one line per check (name, kind, whole time,
  # translation, TLC, runs of TLC, all in ms, and the invariant for
  # which node_steps: :together was given up, if it was), to see where a
  # suite's time goes.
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
            length(stats[:tlc_runs] || []),
            stats[:node_steps_first][:why]
          ],
          ","
        )

      File.write!(path, line <> "\n", [:append])
    end

    # GLA_STATES=FILE: name, kind, states generated, distinct states (to
    # compare the cost of a scenario before and after a change)
    if path = System.get_env("GLA_STATES") do
      stats = result.stats

      File.write!(
        path,
        "#{scenario.name},#{result.kind},#{stats[:generated]},#{stats[:distinct]}\n",
        [:append]
      )
    end

    # GLA_OUTCOMES=FILE: name, kind, the property of a counterexample,
    # whether the steps of a node were taken together, how many ends of
    # runs were collected and a hash of them (to compare what a scenario
    # finds with a switch of the kernel on and off)
    if path = System.get_env("GLA_OUTCOMES") do
      ends = result.terminals && Enum.sort(result.terminals)

      File.write!(
        path,
        "#{scenario.name},#{result.kind},#{inspect(result.property)}," <>
          "#{GlaPlus.Scenario.node_steps?(scenario) and result.stats[:node_steps_first] == nil}," <>
          "#{ends && length(ends)},#{:erlang.phash2(ends, 4_294_967_296)}\n",
        [:append]
      )
    end
  end

  # (GlaFarOk: only a step that told another node something before all
  # others was too early, for a link that goes or a timer that is due at
  # the same moment; the rest of node_steps: :together stays)
  defp run_steps(scenario, options) do
    case run_scenario(scenario, options) do
      %__MODULE__{kind: :node_steps_apart, property: "GlaFarOk"} = first
      when scenario.node_steps != :forced_near ->
        again = run_steps(%{scenario | node_steps: :forced_near}, options)
        %{again | stats: Map.put(again.stats, :node_steps_far, tried(first))}

      %__MODULE__{kind: :node_steps_apart} = first ->
        again = run_scenario(%{scenario | node_steps: :forced_apart}, options)
        %{again | stats: Map.put(again.stats, :node_steps_first, tried(first))}

      # A process whose steps go first can reach a bound (a mailbox, an
      # integer, the stack), a budget or the time limit before the
      # receiver of an earlier message can crash. Whatever stopped the
      # search, try the ordinary order once, with exactly the same
      # bounds. Never promote such an end to a pass, even if the second
      # search passes.
      %__MODULE__{kind: :inconclusive} = first ->
        if Scenario.node_steps?(scenario) and stopped?(first) do
          again = run_scenario(%{scenario | node_steps: :forced_apart}, options)
          attempt = Map.put(tried(first), :why, first.reason)
          result = if again.kind == :pass, do: first, else: again
          %{result | stats: Map.put(result.stats, :node_steps_first, attempt)}
        else
          first
        end

      result ->
        result
    end
  end

  # Whether an inconclusive search was stopped before it had seen every
  # state. Not when it was finished and no run ended well (vacuous: with
  # the steps together the same runs end the same way), and not when TLC
  # was never started (the translation took too long).
  defp stopped?(%{reason: "vacuous: " <> _}), do: false
  defp stopped?(%{stats: stats}), do: is_map_key(stats, :tlc_ms)

  # what an attempt cost that was given up, and why: the invariant that
  # failed in it
  defp tried(first) do
    first.stats
    |> Map.take([:generated, :distinct, :tlc_ms])
    |> Map.put(:why, first.property)
  end

  # The guard comparisons run TLC with a config of their own. They need
  # the very same model, but no preliminary search or verdict.
  @doc false
  def prepare!(scenario) do
    scenario = scenario |> Scenario.new() |> Scenario.check_search!() |> with_seed()

    case build(scenario, []) do
      %__MODULE__{} = result -> raise "no model: " <> format(result)
      %{dir: dir} -> dir
    end
  end

  defp run_scenario(scenario, options) do
    case build(scenario, trace_ets: options.trace_ets) do
      %__MODULE__{} = result -> result
      model -> check(model, options)
    end
  end

  @doc false
  def branch_model(scenario), do: build(scenario, branches: true)

  defp build(scenario, opts) do
    GlaPlus.Profile.phase(:compile)

    compiled_mods =
      Loader.compile_files(scenario.files) |> Enum.map(&elem(&1, 0))

    opts =
      if opts[:branches],
        do: Keyword.put(opts, :branches, compiled_mods ++ scenario.modules),
        else: opts

    stub_mods = for {_original, {mod, _fun}} <- scenario.stubs, do: mod
    # (and the modules a law is given by name, as in {Mod, :fun}: the
    # functions it calls)
    prop_mods =
      Enum.flat_map(Scenario.elixir_props(scenario), fn {_kind, mod, _fun, args} ->
        [mod | named_mods(args, scenario.ebin)]
      end)

    scenario = %{
      scenario
      | modules: Enum.uniq(scenario.modules ++ compiled_mods ++ stub_mods ++ prop_mods)
    }

    t0 = System.monotonic_time(:millisecond)
    GlaPlus.Profile.phase(:translate)
    stubs_defined!(scenario)
    covers_defined!(scenario)

    case unreadable(scenario) do
      nil -> translated(scenario, t0, opts)
      reason -> %__MODULE__{kind: :unsupported, exhaustive: false, reason: reason, stats: %{}}
    end
  end

  # A stub of a function that is not there (a misspelt name, a wrong
  # arity) replaces nothing: the code runs the function it calls, and the
  # check is one without what the stub was to bring (a failure, a choice).
  # (A stub of a function that is there and that this scenario's code
  # does not call is allowed: a map of stubs can serve several scenarios.)
  defp stubs_defined!(scenario) do
    for {{m, f, a}, _stub} <- scenario.stubs,
        functions = functions(m, scenario.ebin),
        functions != :unknown,
        {f, a} not in functions do
      arities = for {^f, n} <- functions, do: n

      hint =
        if arities == [],
          do: "",
          else: "; #{inspect(m)}.#{f} has the arities #{inspect(Enum.sort(arities))}"

      raise ArgumentError,
            "stubs: #{inspect(m)}.#{f}/#{a} is not a function of #{inspect(m)}, so the stub would replace nothing" <>
              hint
    end

    :ok
  end

  # An entry of cover: whose function is not there would never be true:
  # the scenario would be reported as not covered, or the function's
  # call as unsupported, for a typo. Said before anything is translated.
  defp covers_defined!(scenario) do
    for {name, _at, m, f, args} <- Scenario.covers(scenario),
        functions = functions(m, scenario.ebin),
        functions != :unknown,
        {f, 1 + length(args)} not in functions do
      arities = for {^f, n} <- functions, do: n

      hint =
        if arities == [],
          do: "",
          else: "; #{inspect(m)}.#{f} has the arities #{inspect(Enum.sort(arities))}"

      raise ArgumentError,
            "cover: #{inspect(name)}: #{inspect(m)}.#{f}/#{1 + length(args)} is not a function of #{inspect(m)} (it is called with the view and #{length(args)} argument(s))" <>
              hint
    end

    :ok
  end

  # the functions of a module, exported and local, or :unknown when its
  # compiled code cannot be read (unreadable/1 says so)
  defp functions(module, ebin) when is_atom(module) do
    with {:ok, bin} <- Loader.beam(module, ebin),
         {:ok, {_, [exports: exports, locals: locals]}} <-
           :beam_lib.chunks(bin, [:exports, :locals]) do
      exports ++ locals
    else
      _ -> :unknown
    end
  end

  defp functions(_module, _ebin), do: :unknown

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
    end) || other_version(scenario)
  end

  # (a module that the model stands for, as it is in this installation)
  defp other_version(scenario) do
    mod = Compiler.other_version(scenario.modules, scenario.ebin, scenario.registry)

    if mod do
      "#{inspect(mod)} in the scenario's ebin: or files: is not the installed one, and the model has code of its own in the place of #{inspect(mod)}: the version given would not be run" <>
        if(mod == Registry, do: " (with registry: :source it is)", else: "")
    end
  end

  defp translated(scenario, t0, opts) do
    case translate(scenario, opts) do
      {:ok, {code, compiled}} ->
        prepare(scenario, code, compiled, System.monotonic_time(:millisecond) - t0)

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
  defp translate(scenario, opts) do
    parent = self()
    ref = make_ref()

    {pid, mon} =
      spawn_monitor(fn ->
        answer =
          try do
            {:ok, Emit.code(scenario, opts)}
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

  defp prepare(scenario, code, compiled, translate_ms) do
    GlaPlus.Profile.phase(:prepare)

    names =
      Keyword.keys(scenario.servers) ++
        Keyword.keys(scenario.statems) ++
        Keyword.keys(scenario.clients) ++ Emit.spares(scenario, compiled)

    constants =
      Enum.map(names, &{&1, &1}) ++
        RunDir.bound_constants() ++
        if(scenario.async_signals == :all,
          do: [GlaMailTravels: "<- GlaMailTravelsOn"],
          else: []
        ) ++
        if(operations?(scenario), do: [GlaMarksTimers: "<- GlaMarksTimersOn"], else: [])

    if compiled.branches do
      diagnostics = Map.new(compiled.diagnostics, &{&1.id, unsupported_text(&1)})

      GlaPlus.Coverage.prepare(scenario, code, compiled.branches, constants)
      |> Map.put(:diagnostics, diagnostics)
    else
      prepare_check(scenario, code, compiled, translate_ms, constants)
    end
  end

  defp prepare_check(scenario, code, compiled, translate_ms, constants) do
    extends = if scenario.props, do: Path.basename(scenario.props, ".tla"), else: "GlaKernel"

    share =
      not is_nil(observation(scenario)) and FollowUp.enabled?(scenario) and
        marked_indices(scenario) == []

    # Only the independent enumeration of ends. Keep the full protocol for
    # traces, user TLA+, the quiet clock and checks with other reductions.
    outcomes =
      if scenario.connect_all and length(scenario.nodes) == 3 and scenario.clock != :quiet and
           not Scenario.node_steps?(scenario) and is_nil(scenario.props) and not share and
           not operations?(scenario) and not calls?(scenario) and
           not is_nil(observation(scenario)),
         do: constants ++ [GlaGather: "<- GlaGatherOn", GlaPack: "<- GlaPackOn"],
         else: constants

    dir =
      RunDir.prepare(
        scenario.name,
        tla_files(scenario),
        Map.merge(
          Map.new(abstract_specs(scenario), fn a -> {a.module <> ".tla", a.text} end),
          %{
            "GlaCode.tla" => code,
            "MC.tla" =>
              RunDir.root(
                extends,
                observation(scenario),
                scenario.bounds,
                extra(scenario) <> sim_normalize(scenario),
                if(share, do: FollowUp.operators(), else: "")
              ),
            "MC.cfg" =>
              cfg(
                scenario,
                constants,
                generic(scenario) ++
                  invariants(scenario) ++
                  if(Scenario.node_steps?(scenario),
                    do: @steps_apart,
                    else: []
                  ) ++ if(by_views?(scenario), do: ["GlaSmall"], else: []),
                scenario.properties ++
                  for({_, i} <- Enum.with_index(scenario.refines, 1), do: "GlaRefines#{i}") ++
                  for({_, name, _} <- temporal(scenario), do: name),
                sim_next(scenario) ++
                  if(marked_indices(scenario) == [], do: [], else: [init: "GlaCoverInit"]) ++
                  if(temporal(scenario) == [], do: [], else: [view: false])
              ),
            # Collect the ends of the runs that finish, even when the
            # main check has already found a deadlock.
            "outcomes.cfg" =>
              cfg(
                scenario,
                outcomes,
                generic(scenario) ++
                  if(Scenario.node_steps?(scenario),
                    do: @steps_apart,
                    else: []
                  ),
                [],
                deadlock: false
              ),
            "probe.cfg" => cfg(scenario, constants, ["GlaNotSuccess"])
          }
          |> Map.merge(cover_configs(scenario, constants))
          |> Map.merge(temporal_configs(scenario, constants))
          |> Map.merge(by_views(scenario, constants))
        )
      )

    %{
      scenario: scenario,
      dir: dir,
      compiled: compiled,
      constants: constants,
      share: share,
      extends: extends,
      translate_ms: translate_ms,
      code_bytes: byte_size(code)
    }
  end

  # Inputs already owns the JVM for the entire group.
  defp check(%{input: _} = model, options), do: run_checks(model, options)

  defp check(%{share: true} = model, options) do
    TLC.with_follow_up(model.dir, fn -> run_checks(model, options) end)
  end

  defp check(model, options), do: run_checks(model, options)

  defp run_checks(model, options) do
    %{scenario: scenario, dir: dir, compiled: compiled} = model

    result = %__MODULE__{
      dir: dir,
      exhaustive: false,
      assumptions: assumptions(scenario, compiled),
      search: scenario.search
    }

    Process.put(:gla_tlc_runs, [])
    key = if options.cache, do: GlaPlus.CheckCache.key(dir, scenario)

    {out, hit} =
      case GlaPlus.CheckCache.fetch(key) do
        {:ok, raw} ->
          File.write!(Path.join(dir, "MC.out"), raw)
          {Output.parse(raw), true}

        :miss ->
          {tlc(dir, "MC.cfg", scenario, "MC.tla", model[:input])
           |> many_states(dir, scenario)
           |> wait_cycle(dir, scenario, model.constants), false}
      end

    result = classify(result, out, compiled, dir, scenario) |> covered(out, scenario)

    result =
      if observation(scenario) && result.kind == :counterexample &&
           not Scenario.random?(scenario),
         do: add_terminals(result, model),
         else: result

    result =
      one_outcome(result, model, out.raw, options.one_outcome_trace)
      |> not_covered(never_held(out, scenario))
      |> not_compared(out, scenario)
      |> ends_not_known(scenario)

    # (what an Elixir function observed is given as Elixir terms)
    result =
      if (is_tuple(scenario.observe) or observation(scenario) == "GlaDefaultObs") and
           is_list(result.terminals),
         do: %{
           result
           | terminals: Enum.map(result.terminals, &Value.to_elixir/1),
             elixir_terminals: true
         },
         else: result

    # where the time went: translating, and every run of TLC (reading the
    # module and exploring; TLC's own "states" line tells the two apart)
    runs = Enum.reverse(Process.delete(:gla_tlc_runs))

    result = %{
      result
      | stats:
          Map.merge(result.stats, %{
            translate_ms: model.translate_ms,
            tlc_ms: runs |> Enum.map(&elem(&1, 1)) |> Enum.sum(),
            tlc_runs: runs,
            code_bytes: model.code_bytes
          })
    }

    result =
      if hit do
        %{result | stats: Map.put(result.stats, :cache_hit, true)}
      else
        GlaPlus.CheckCache.store(key, result, out.raw)
        result
      end

    write_manifest(dir, scenario, compiled, result)
    with_states(result, scenario, Process.delete(:gla_rendered))
  end

  # (the lines of a trace leave out what a replay that forces the order of
  # the signals needs: which of them are on their way)
  defp with_states(
         %{kind: :counterexample, trace: trace} = result,
         %{nodes: nodes, async_signals: async},
         {states, trace}
       )
       when nodes != [] or async == :all,
       do: %{result | states: :erlang.term_to_binary(states, [:compressed])}

  defp with_states(result, _scenario, _rendered), do: result

  # A TLC config of the scenario (RunDir.cfg/4). With Laws.answered/1 the model
  # has a variable of its own, so another first state and next step.
  defp cfg(scenario, constants, invariants, properties \\ [], opts \\ []) do
    # (GlaMarkedStep: a law of operations, whose variables the view has too. It
    # has the step of Laws.answered/1 in it, marked_text/1)
    own =
      cond do
        operations?(scenario) ->
          [init: "GlaMarkedInit", next: "GlaMarkedStep", view: "GlaMarkedView"]

        calls?(scenario) ->
          [init: "GlaOwedInit", next: "GlaOwedStep"]

        true ->
          []
      end

    RunDir.cfg(
      constants,
      invariants,
      properties,
      own |> Keyword.merge(last_view(scenario)) |> Keyword.merge(opts)
    )
  end

  # `last` is not in the VIEW: of two steps that lead to one state TLC keeps the
  # first one's, and an invariant that asks `last` never sees the other. So what
  # such a check says of a state is in the view (it adds no states to a check
  # that passes), and all of `last` where the scenario's own TLA+ can read it,
  # or asks for fairness, for which each step has to be there (step 216).
  defp last_view(scenario) do
    cond do
      reads_last?(scenario) -> [view: false]
      :no_unexpected_messages in scenario.checks -> [view: "GlaLastView"]
      true -> []
    end
  end

  defp last_view_text(scenario) do
    if last_view(scenario) == [view: "GlaLastView"],
      do:
        "GlaLastView == <<#{if operations?(scenario), do: "GlaMarkedView", else: "view"}, GlaCheck_no_unexpected_messages>>\n",
      else: ""
  end

  # Scan the same files TLC gets. EXTENDS can span lines, INSTANCE can
  # rename operators, and comment delimiters can occur in strings. A hit
  # in a comment or an unused module only costs extra states. Kernel and
  # generated Gla* operators can also expose last (e.g. GlaFairVars).
  # Exempt the module name itself: every property extends GlaKernel.
  defp reads_last?(scenario) do
    names = scenario.invariants ++ scenario.properties

    Enum.any?(names, &(is_binary(&1) and mentions_last?(&1))) or
      Enum.any?(tla_files(scenario), &mentions_last?(File.read!(&1)))
  end

  defp mentions_last?(text), do: text =~ ~r/last|vars|[WS]F_|Gla(?!Kernel\b)/

  # The property module and every other TLA+ module next to it (it may
  # EXTEND or INSTANCE them).
  defp tla_files(%{props: nil}), do: []

  defp tla_files(%{props: props}),
    do: Enum.uniq([props | Path.wildcard(Path.join(Path.dirname(props), "*.tla"))])

  defp tlc(dir, config, scenario, module \\ "MC.tla", input \\ nil) do
    t = System.monotonic_time(:millisecond)

    out =
      case TLC.run(dir,
             input: input,
             config: config,
             module: module,
             timeout: scenario.timeout,
             workers: scenario.workers,
             simulate: random_opts(scenario)
           ) do
        {:finished, raw} -> Output.parse(raw)
        {:timeout, raw} -> %Output{outcome: :timeout, raw: raw, stats: Output.parse(raw).stats}
      end

    out = if random_opts(scenario), do: %{out | trace: drop_stutters(out.trace)}, else: out

    Process.put(:gla_tlc_runs, [
      {Path.rootname(config), System.monotonic_time(:millisecond) - t}
      | Process.get(:gla_tlc_runs, [])
    ])

    out
  end

  # A cycle of calls of which a process outside has a tag: that one may answer
  # (`NoWaitCycle` says GLA_WAIT_OPEN and goes on). Whether it can is a
  # question about what comes after, asked when the search has found nothing
  # else. A second search prints each step from such a state, and from the
  # last ones back we find the states with a way to an answer. A cycle without
  # one is a deadlock, and a third search finds the run to it.
  @wait_steps 30_000
  defp wait_cycle(%{outcome: :no_error} = out, dir, scenario, constants) do
    if not Scenario.random?(scenario) and out.raw =~ ~r/^"GLA_WAIT_OPEN"/m do
      wait_module(dir, "")

      cfg = fn invariants ->
        cfg(scenario, constants, invariants, [], deadlock: false, view: "GlaWaitView")
      end

      File.write!(
        Path.join(dir, "wait.cfg"),
        cfg.(["GlaWaitAny"]) <> "ACTION_CONSTRAINT GlaWaitNote\n"
      )

      File.write!(Path.join(dir, "waits.cfg"), cfg.(["GlaWaitAnswered"]))
      steps = tlc(dir, "wait.cfg", scenario, "GlaWait.tla")

      cond do
        steps.raw =~ ~r/^"GLA_WAIT_MANY"$/m ->
          message =
            "calls wait for each other in a cycle that a process outside can answer, in too many states to find out whether it always can (skip_generic: [\"NoWaitCycle\"] leaves this check out)"

          %{steps | outcome: {:gave_up, message}}

        steps.outcome != :no_error ->
          steps

        true ->
          case unanswered(steps.raw) do
            :incomplete ->
              %{steps | outcome: {:gave_up, "could not read all steps of the wait cycles"}}

            {_caller, state} ->
              wait_run(state, dir, scenario)

            nil ->
              out
          end
      end
    else
      out
    end
  end

  defp wait_cycle(out, _dir, _scenario, _constants), do: out

  # The follow-up searches read only the kernel view. Refine it with the
  # printed key while a cycle is open: TLC can print equal values differently
  # (an empty function as <<>> or << >>). Otherwise it may explore only one
  # spelling and the other looks like a dead end in the graph.
  defp wait_module(dir, state) do
    File.write!(Path.join(dir, "GlaWait.tla"), """
    ------------------------------ MODULE GlaWait ------------------------------
    EXTENDS MC, TLC, Integers, Sequences
    ASSUME TLCSet(9, 0)
    GlaWaitAny == TRUE
    GlaWaitOpen == \\E p \\in Procs : GlaInCycle(p)
    GlaWaitView == <<view, IF GlaWaitOpen THEN ToString(view) ELSE "">>
    GlaWaitNote ==
      \\/ ~GlaWaitOpen
      \\/ /\\ TLCSet(9, TLCGet(9) + 1) /\\ (TLCGet(9) <= #{@wait_steps} \\/ Assert(FALSE, "GLA_WAIT_MANY"))
         /\\ view = view /\\ view' = view'
         /\\ \\A p \\in {q \\in Procs : GlaInCycle(q)} : \\E gla_does \\in {GlaWaitStep(p)} :
              PrintT(<<"GLA_WAIT", p, gla_does, ToString(view),
                      IF gla_does = "same" THEN ToString(view') ELSE "">>)
    GlaWaitAnswered ==
      GlaWaitOpen => (view = view /\\ ToString(view) # "#{state}")
    =============================================================================
    """)
  end

  # TLC quotes each view separately. Keep the escapes for GlaWaitAnswered:
  # a delimiter in a user's atom must neither split a state nor hide a step.
  defp unanswered(raw) do
    edge = ~r/^<<"GLA_WAIT", (\w+), "(same|answer|other)", "(.*?)", "(.*)">>$/m

    steps =
      for [_, p, what, from, to] <- Regex.scan(edge, raw),
          do: {{p, from}, what, {p, to}}

    if steps == [] or length(steps) != length(:binary.matches(raw, ~s(<<"GLA_WAIT",))) do
      :incomplete
    else
      first_unanswered(steps)
    end
  end

  # The first state (they are printed in the order of the search) with a call
  # in a cycle from which no step leads to an answer.
  defp first_unanswered(steps) do
    before =
      Enum.group_by(for({from, "same", to} <- steps, do: {to, from}), &elem(&1, 0), &elem(&1, 1))

    good = answerable(for({from, "answer", _} <- steps, do: from), before, MapSet.new())

    # The main search has ruled out a deadlock with no successor. Every
    # edge preserving a cycle must therefore lead to another recorded source.
    sources = MapSet.new(steps, &elem(&1, 0))

    if Enum.all?(Map.keys(before), &(&1 in sources)) do
      Enum.find_value(steps, fn {from, _, _} -> if from not in good, do: from end)
    else
      :incomplete
    end
  end

  defp answerable([], _before, good), do: good

  defp answerable([call | rest], before, good) do
    if call in good,
      do: answerable(rest, before, good),
      else: answerable(Map.get(before, call, []) ++ rest, before, MapSet.put(good, call))
  end

  defp wait_run(state, dir, scenario) do
    wait_module(dir, state)
    found = tlc(dir, "waits.cfg", scenario, "GlaWait.tla")

    case found.outcome do
      {:invariant, "GlaWaitAnswered"} ->
        # (diagnosis and replay read the trace of the verdict there)
        raw =
          String.replace(
            found.raw,
            ~r/^Error: Invariant GlaWaitAnswered is violated/m,
            "Error: Invariant NoWaitCycle is violated"
          )

        File.write!(Path.join(dir, "MC.out"), raw)
        %{found | raw: raw, outcome: {:invariant, "NoWaitCycle"}}

      :no_error ->
        %{
          found
          | outcome: {:error, "a cycle of calls without an answer was not found a second time"}
        }

      _ ->
        found
    end
  end

  # TLC's simulation mode (1.7.4) does not normalize the states of a run:
  # a function built with EXCEPT stays a closure over the state before,
  # so every step of a run made the next one slower (a scenario of three
  # nodes did 38 states in 20 minutes). Comparing every variable with
  # itself, an invariant that is always true and is checked first, makes
  # TLC turn each function into a table, which it keeps.
  #
  # And the next-state relation of the search (sim_next/1): TLC takes a
  # definition apart into actions when its arguments are constants.
  defp sim_normalize(scenario) do
    if Scenario.random?(scenario),
      do:
        "GlaSimNormalize == <<view, last>> = <<view, last>>\nASSUME ~GlaNodeSteps\n" <>
          "GlaSimSearch == GlaSimNext(0)\n",
      else: ""
  end

  # A random search (step 114): Next taken apart into actions, so that a
  # step works out the successors of one process (or one kind of step
  # of the system) instead of all; and a run ends where nothing but the
  # stutter is left, instead of stuttering to the depth (GlaKernel.tla,
  # GlaSimNext and GlaSimGoOn).
  # (with a law of operations every step is one action: GlaMarkedStep)
  defp sim_next(scenario) do
    cond do
      not Scenario.random?(scenario) -> []
      operations?(scenario) -> [constraint: "GlaSimGoOn"]
      true -> [next: "GlaSimSearch", constraint: "GlaSimGoOn"]
    end
  end

  defp random_opts(%{search: {:random, opts}}), do: opts
  defp random_opts(_scenario), do: nil

  # A run of the simulation may stutter (a finished run, or one that
  # waits for a timer, may take the step that changes nothing) before
  # the state that violates a property: a step that left every variable
  # as it was is not a step of the trace.
  defp drop_stutters(trace) do
    own = ["gla_turn", "gla_doze"]
    same = fn a, b -> Map.drop(a.vars, own) == Map.drop(b.vars, own) end

    trace
    |> Enum.zip([nil | trace])
    |> Enum.reject(fn {s, prev} -> prev != nil and same.(s, prev) end)
    |> Enum.with_index(1)
    |> Enum.map(fn {{s, _}, n} -> %{s | n: n} end)
  end

  @doc false
  def random_trace(raw) do
    out = Output.parse(raw)
    {out.outcome, lines(drop_stutters(out.trace))}
  end

  defp classify(result, %Output{} = out, compiled, dir, scenario) do
    result = %{result | stats: Map.merge(out.stats, random_stats(scenario))}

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

          ["unsupported", id] when id in -21..-11//1 ->
            text =
              case id do
                -11 ->
                  "raise/1 or reraise/2 with a module held in a variable, or with a value that is no exception (its message is made with inspect)"

                -12 ->
                  "rescue of an error {:badarg, term}, or of {:badkey, key, term} with a term that is no map: the message of the exception is made with inspect"

                -13 ->
                  "inspect of a struct, of a float, of an improper list or of text that is not ASCII"

                -14 ->
                  "to_existing_atom (binary_to_existing_atom, list_to_existing_atom) of a name that no code of the scenario contains: the BEAM may have that atom (OTP, Elixir and the dependencies make many), the model cannot know"

                -15 ->
                  "a function of lists (map, foldl, filter) given something that is no list: the reason it ends with differs between releases of OTP"

                -18 ->
                  "a negative floating-point zero, which exact fractions cannot represent"

                -19 ->
                  "a map iterator ordered by a custom comparison function"

                -20 ->
                  ":ets.next/2 or :ets.prev/2 on a table that is neither a set nor an ordered_set"

                -21 ->
                  ":ets.next/2 or :ets.prev/2 of a key that is no longer in a set which is fixed (safe_fixtable/2): the BEAM continues from where the key was, in an order of the keys the model does not have"

                -17 ->
                  "inspect/2 with options other than limit: :infinity and printable_limit: :infinity"
              end

            %{result | kind: :unsupported, reason: text, trace: render(out.trace)}

          ["unsupported", id] when id in [-195, -196, -218] ->
            text =
              case id do
                -195 ->
                  ":ets.select/1 on a table that is no ordered_set, when rows that were not handed out yet have changed since the batch before: what the BEAM hands out then depends on its own order of the rows"

                -196 ->
                  ":ets.info/1 or the size from :ets.info/2 of a private table of another process: the owner's writes of a private table are not steps of their own"

                -218 ->
                  "a full select batch on a hash table inside code that cannot take a choice"
              end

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

          ["overflow", "stack", who] ->
            %{
              result
              | kind: :inconclusive,
                reason: "stack bound exceeded at #{Value.pid(who)}",
                return_stack:
                  return_stack(
                    List.last(out.trace).vars,
                    who,
                    compiled,
                    Map.get(scenario.bounds, :max_stack, 16)
                  ),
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

      {:invariant, "GlaAbsInv" <> rest} ->
        [i, name] = String.split(rest, "_", parts: 2)
        spec = Enum.at(abstract_specs(scenario), String.to_integer(i) - 1)

        %{
          result
          | kind: :counterexample,
            property: "#{spec.module}.#{name}",
            violated: %{kind: :invariant, name: "#{spec.module}.#{name}"},
            reason:
              "an invariant of the abstract specification is false in a state that is reached",
            trace: render(out.trace)
        }

      {:invariant, inv} when inv in @steps_apart ->
        %{result | kind: :node_steps_apart, property: inv}

      {:invariant, "GlaPropOk" <> i} ->
        prop = Enum.at(Scenario.elixir_props(scenario), String.to_integer(i) - 1)

        %{
          result
          | kind: :unsupported,
            reason: prop_failure(prop_name(prop), out.raw, compiled),
            trace: render(out.trace)
        }

      {:invariant, "GlaElixir" <> i} ->
        {kind, mod, fun, args} =
          prop = Enum.at(Scenario.elixir_props(scenario), String.to_integer(i) - 1)

        %{
          result
          | kind: :counterexample,
            property: prop_name(prop),
            # (two entries of one function have one name: which one it is)
            violated: %{
              kind: kind,
              index: String.to_integer(i),
              module: mod,
              function: fun,
              args: args,
              finished: kind == :finally or finished(out.raw, i)
            },
            reason:
              if(kind == :finally,
                do: "the function is false for a run that has ended",
                else: "the function is false in a state that is reached"
              ) <>
                GlaPlus.Operation.Reason.text(prop, out) <>
                orphans_text(prop, out) <>
                if(args == [],
                  do: "",
                  else: "; it was given #{inspect(args)}" <> seen(out.trace, scenario)
                ),
            trace: render(out.trace)
        }

      {:invariant, "GlaCheck_" <> name} ->
        %{
          result
          | kind: :counterexample,
            property: name,
            violated: %{kind: :check, name: String.to_atom(name)},
            reason: check_text(name),
            trace: render(out.trace)
        }

      {:invariant, name} ->
        %{
          result
          | kind: :counterexample,
            property: name,
            violated: %{kind: :invariant, name: name},
            trace: render(out.trace)
        }

      {:property, where} ->
        case never(out, dir, scenario) do
          {i, out} ->
            never_text(result, i, out, scenario)

          nil ->
            %{
              result
              | kind: :counterexample,
                property:
                  Enum.join(
                    scenario.properties ++
                      for(a <- abstract_specs(scenario), do: "refines #{a.module}"),
                    ", "
                  ),
                violated: %{kind: :property},
                reason: "violated at #{where}",
                trace: render(out.trace)
            }
        end

      :deadlock ->
        %{
          result
          | kind: :counterexample,
            property: "Deadlock",
            violated: %{kind: :deadlock},
            reason: "processes are stuck without being finished",
            trace: render(out.trace)
        }

      {:bound, message} ->
        %{result | kind: :inconclusive, reason: message, trace: render(out.trace)}

      {:assert, message} ->
        %{result | kind: :unsupported, reason: message, trace: render(out.trace)}

      :timeout ->
        %{
          result
          | kind: :inconclusive,
            reason:
              "TLC did not finish within #{scenario.timeout} s" <>
                if(Scenario.random?(scenario),
                  do:
                    " (a random search of #{random_text(scenario)}: it was stopped before its runs were done)",
                  else: ""
                )
        }

      {:gave_up, message} ->
        %{result | kind: :inconclusive, reason: message}

      {:error, message} ->
        %{result | kind: :inconclusive, reason: "TLC failed: " <> message}

      :no_error when result.search != :exhaustive ->
        no_violation_found(result, out, scenario)

      :no_error ->
        # A pass only counts if a successful run exists at all. The run
        # that checked the properties says when it has seen one
        # (GlaSuccessProbe).
        lines = String.split(out.raw, ~r/\r?\n/)
        reached = ~s("GLA_SUCCESS_REACHED") in lines

        # (of leads_to: the second predicate, where the first was true)
        seen = &(~s("GLA_COVER_#{&1}") in lines)

        unseen =
          for(i <- eventually_indices(scenario), not seen.(i), do: i) ++
            for i <- leads_to_indices(scenario), seen.(i), not seen.(i + 1), do: i + 1

        # (with `eventually:` a program that never ends is no vacuous one:
        # each predicate is true at some state of every fair run, and what
        # `leads_to:` never came to is reported by not_covered/2. What is
        # asked of the ends of runs still needs an end.)
        endless = temporal(scenario) != [] and not asks_ends?(scenario)

        result = %{
          result
          | terminals: if(observation(scenario), do: out.terminals),
            limits: search_limits(lines, scenario)
        }

        if unseen == [] and (reached or endless) do
          %{result | kind: :pass, exhaustive: result.limits == []}
        else
          # The observations are still real; only "pass" is withheld.
          %{
            result
            | kind: :inconclusive,
              reason:
                if(unseen == [],
                  do:
                    "vacuous: no run reaches a successful terminal state" <>
                      unnamed_exit(scenario, out),
                  else: cut_before(unseen, result.limits, scenario)
                )
          }
        end
    end
  end

  # Whether the scenario asks something of the ends of runs.
  defp asks_ends?(scenario) do
    scenario.finally != [] or scenario.cover_finally != [] or !!observation(scenario) or
      scenario.checks -- [:no_unexpected_messages] != []
  end

  # No run is a counterexample of `eventually:`, and none makes the
  # predicate true either: each is cut off by a budget before it does.
  defp cut_before(unseen, limits, scenario) do
    names =
      Enum.map_join(unseen, ", ", &prop_name(Enum.at(Scenario.elixir_props(scenario), &1 - 1)))

    key =
      if Enum.any?(unseen, &(&1 in eventually_indices(scenario))),
        do: "eventually:",
        else: "leads_to:"

    "#{key} no run makes #{names} true within the bounds" <>
      if(limits == [], do: "", else: " (#{Enum.join(limits, "; ")})")
  end

  # Which entry of `eventually:` or `leads_to:` a violated temporal property
  # is, with TLC's output for it: TLC does not name the property. With one
  # there is no question; else each entry is checked by itself, in a run of
  # its own, until one is violated (nil: one of `properties:` or `refines:`).
  defp never(%{entry: {_, _} = found}, _dir, _scenario), do: found

  defp never(out, dir, scenario) do
    case temporal(scenario) do
      [] ->
        nil

      [{i, _, _}] when scenario.properties == [] and scenario.refines == [] ->
        {i, out}

      entries ->
        Enum.find_value(entries, fn {i, _name, config} ->
          one = tlc(dir, config, scenario)
          if match?({:property, _}, one.outcome), do: {i, one}
        end)
    end
  end

  # (somebody waits for a time that does not come: in a loop the clock stands,
  # for it never goes back)
  defp no_time(%{clock: :quiet}, [_ | _] = states) do
    vars = List.last(states).vars
    now = Value.get(vars["sys"], "now")
    later? = &(is_integer(&1) and &1 > now)

    timers =
      case Value.get(vars["sys"], "timers") do
        {:set, timers} -> Enum.any?(timers, &later?.(Value.get(&1, "at")))
        _ -> false
      end

    waits =
      case vars["frame"] do
        {:fun, frames} ->
          Enum.any?(frames, fn {_, f} -> later?.(Value.get(Value.get(f, "wait"), "at")) end)

        _ ->
          false
      end

    if timers or waits,
      do:
        " and in which no time passes, though a timer or a timeout waits for its time (clock: :quiet lets time pass only when no process can take a step; clock: true asks the same without that)",
      else: ""
  end

  defp no_time(_scenario, _states), do: ""

  defp never_text(result, i, out, scenario) do
    prop = Enum.at(Scenario.elixir_props(scenario), i - 1)
    # (TLC's last "state" of a run that stutters has no variables)
    states = Enum.reject(out.trace, &(&1.vars == %{}))

    {loop, how} =
      case out.loop do
        {:back, n} -> {n, "a run that never ends" <> no_time(scenario, states)}
        _ -> {nil, stopped_text(states, cuts?(result.dir))}
      end

    result = %{result | kind: :counterexample, loop: loop, trace: render(states)}

    case prop do
      {:eventually, mod, fun, args} ->
        %{
          result
          | property: prop_name(prop),
            violated: %{kind: :eventually, index: i, module: mod, function: fun, args: args},
            reason:
              "the function is true in no state of #{how}" <>
                if(args == [], do: "", else: "; it was given #{inspect(args)}")
        }

      {:leads_from, mod, fun, args} ->
        {:leads_to, to_mod, to_fun, to_args} =
          to = Enum.at(Scenario.elixir_props(scenario), i)

        step = open_step(result.dir, i, out.raw, scenario)

        given =
          for {p, [_ | _] = args} <- [{prop, args}, {to, to_args}],
              do: "#{prop_name(p)} was given #{inspect(args)}"

        %{
          result
          | property: "#{prop_name(prop)} leads to #{prop_name(to)}",
            violated: %{
              kind: :leads_to,
              index: i,
              module: mod,
              function: fun,
              args: args,
              to: {to_mod, to_fun, to_args},
              step: step
            },
            reason:
              "#{prop_name(prop)} is true #{at_step(step)}, and #{prop_name(to)} is true neither there nor in any later state of #{how}" <>
                Enum.map_join(given, "", &("; " <> &1)) <> owed_request(prop, states)
        }
    end
  end

  # The request that Laws.answered/1 found without an answer: the one that
  # gla_owed has at the end of the run, when it was made and how it was over.
  defp owed_request({_, GlaPlus.Laws.Distributed, :call_taken, [server, caller]}, states) do
    [server, caller] = for p <- [server, caller], do: {:mv, Atom.to_string(p)}
    wait = &Value.get(Value.get(&1.vars["frame"], caller), "wait")

    with [_ | _] <- states,
         [_, _] = ref <- Value.get(List.last(states).vars["gla_owed"], [server, caller]),
         {_, [made | _] = since} <-
           Enum.split_while(states, &(Value.get(wait.(&1), "ref") != ref)) do
      timeouts = &Value.get(&1.vars["sys"], "ctmo")

      how =
        case Enum.split_while(since, &(Value.get(wait.(&1), "ref") == ref)) do
          {_, []} ->
            "#{Value.pid(caller)} waits in it for ever"

          {waiting, [over | _]} ->
            if(timeouts.(List.last(waiting)) == timeouts.(over),
              do: "it ended without an answer in step #{over.n - 1}",
              else: "it timed out in step #{over.n - 1}"
            )
        end

      "; the request without an answer is the call that #{Value.pid(caller)} made to #{Value.pid(server)} in step #{made.n - 1}, #{call_text(Value.get(wait.(made), "mfa"))}: #{how}"
    else
      _ -> ""
    end
  end

  defp owed_request(_prop, _states), do: ""

  defp call_text({:rec, %{"t" => [mod, fun, {:rec, %{"l" => args}}]}}),
    do: "#{short(mod)}.#{Value.to_elixir(fun)}(#{Enum.map_join(args, ", ", &short/1)})"

  defp call_text(other), do: short(other)

  # The state of a counterexample of leads_to: in which the first predicate
  # was true and stayed without the second: the first such state after the
  # last one with the second. TLC's trace does not say what the predicates
  # were, so they are asked again, in a run whose initial states are those of
  # the trace, as TLC wrote them. (nil: that run did not answer)
  defp open_step(dir, i, raw, scenario) do
    texts = Output.state_texts(raw)

    File.write!(Path.join(dir, "GlaTrace.tla"), """
    ------------------------------ MODULE GlaTrace ------------------------------
    EXTENDS MC, TLC, Integers, Sequences
    VARIABLE gla_n
    #{Enum.map_join(texts, "\n", fn {n, text} -> "GlaAt#{n} ==\n" <> text end)}
    GlaTraceInit == TLCSet(1, FALSE) /\\ TLCSet(2, FALSE) /\\ TLCSet(3, FALSE) /\\ TLCSet(4, FALSE) /\\ TLCSet(8, FALSE)
      /\\ (#{Enum.map_join(texts, " \\/ ", fn {n, _} -> "(gla_n = #{n} /\\ GlaAt#{n})" end)})
    GlaTraceNext == FALSE /\\ UNCHANGED <<vars, gla_turn, gla_doze, gla_far, gla_n>>
    GlaTraceSays == PrintT(<<"GLA_HELD", <<gla_n, GlaHeld#{i}, GlaHolds#{i + 1}>>>>)
    =============================================================================
    """)

    [constants | _] =
      dir |> Path.join("leads_to_#{i}.cfg") |> File.read!() |> String.split("INIT ")

    File.write!(Path.join(dir, "trace.cfg"), """
    #{constants}INIT GlaTraceInit
    NEXT GlaTraceNext
    CHECK_DEADLOCK FALSE
    INVARIANTS
      GlaTraceSays
    """)

    said =
      for {[n, p, q], _} <-
            Output.printed(tlc(dir, "trace.cfg", scenario, "GlaTrace.tla").raw, "GLA_HELD"),
          do: {n, p, q}

    if length(said) == length(texts) do
      said
      |> Enum.sort(:desc)
      |> Enum.take_while(fn {_, _, q} -> not q end)
      |> Enum.reverse()
      |> Enum.find_value(fn {n, p, _} -> p && n end)
    end
  end

  defp at_step(nil), do: "in some state"
  defp at_step(1), do: "at the start (step 0)"
  defp at_step(n), do: "after step #{n - 1}"

  # A run after whose last step nothing changes any more: it has ended, or
  # a process takes a step for ever that leads to the state it was in, or
  # nothing more is certain to happen. (A process in the middle of its code
  # whose own step was not the last one could take one: it is a cut then.)
  defp stopped_text(states, cuts?) do
    vars = if states == [], do: %{}, else: List.last(states).vars

    procs =
      case vars["status"] do
        {:fun, pairs} -> for {p, s} <- pairs, Value.get(s, "alive"), do: p
        _ -> []
      end

    pc = &Value.get(Value.get(vars["frame"], &1), "pc")
    waits = &Value.get(Value.get(Value.get(vars["frame"], &1), "wait"), "w")

    # (what a gen_statem has made itself: next_event)
    own = fn p ->
      case Value.get(Value.get(vars["sys"], "sm"), p) do
        nil -> []
        sm -> Value.get(sm, "q") || []
      end
    end

    goes = &(pc.(&1) not in ["idle", "done", "exited"] and waits.(&1) == false)
    busy = Enum.find(procs, &(goes.(&1) or (pc.(&1) == "idle" and own.(&1) != [])))
    quiet = &(pc.(&1) == "done" or (pc.(&1) == "idle" and Value.get(vars["mbox"], &1) == []))
    signals = Value.get(vars["sys"], "doomed")

    cond do
      states == [] ->
        "a run in which nothing is certain to happen"

      busy && cuts? ->
        "a run that is stuck: #{cut_text(Value.pid(busy), vars["last"], busy)}"

      busy ->
        "a run in which #{Value.pid(busy)} repeats a step for ever that changes nothing"

      Enum.all?(procs, quiet) and signals in [nil, {:set, []}] ->
        "a run that has ended"

      true ->
        "a run that is stuck: after the last step nothing more is certain to happen" <>
          if(cuts?, do: " (a cut, Node.disconnect/1, can happen or not)", else: "")
    end
  end

  defp cut_text(name, last, proc) do
    cut = "the next step of #{name} cuts a link between two nodes, which can happen or not"
    if Value.get(last, "p") == proc, do: cut <> " (or it changes nothing)", else: cut
  end

  defp cuts?(dir), do: File.read!(Path.join(dir, "GlaCode.tla")) =~ ~s[OSys("disconnect"]

  # Why a run that ended may not count as successful (SuccessTerminal in
  # GlaKernel.tla). Which exit it was is not in the result. Without
  # allow_crash an exit that is not normal has been reported as NoCrash,
  # and only a client can be the cause. Nothing is said when the probe of
  # the ends has seen that no run ended at all.
  defp unnamed_exit(scenario, out) do
    generic = generic(scenario)

    cond do
      observation(scenario) && out.terminals == [] ->
        ""

      "NoCrash" in generic ->
        ". A client that ends with an exit (:normal too) counts as successful only when expect_exit: names it with that reason"

      true ->
        ". A process that ends with a reason that is not normal, and a client that ends with any exit, count as successful only when expect_exit: names them with that reason, also with allow_crash: true"
    end
  end

  # What Laws.no_orphan_workers/3 found, as the model printed it, and the step
  # in which each of those processes was started or ended.
  defp orphans_text({_kind, GlaPlus.Laws.Distributed, :no_orphan_workers, _args}, out) do
    # (two workers can each find such a state, and the trace is of one: when
    # they do not say the same, it is not known)
    case out.raw |> Output.printed("GLA_ORPHANS") |> Enum.map(&elem(&1, 0)) |> Enum.uniq() do
      [{:rec, %{"l" => found}}] -> ": " <> Enum.map_join(found, "; ", &orphan_text(&1, out.trace))
      _ -> ""
    end
  end

  # ... and Laws.membership_consistent/4, of which watcher and notification.
  defp orphans_text({_kind, GlaPlus.Laws.Distributed, :membership_consistent, _args}, out) do
    case out.raw |> Output.printed("GLA_ORPHANS") |> Enum.map(&elem(&1, 0)) |> Enum.uniq() do
      [{:rec, %{"l" => found}}] -> ": " <> Enum.map_join(found, "; ", &misfit_text/1)
      _ -> ""
    end
  end

  defp orphans_text(_prop, _out), do: ""

  defp misfit_text({:rec, %{"t" => [what, watcher, n, member]}}) do
    {watcher, member} = {short(watcher), short(member)}

    case {Value.to_elixir(what), Value.to_elixir(n)} do
      {:joined_twice, 0} ->
        "#{watcher} has #{member} twice in its snapshot"

      {:joined_twice, n} ->
        "#{watcher} was told in notification #{n} that #{member} joined, and had it already"

      {:never_in, n} ->
        "#{watcher} was told in notification #{n} that #{member} left, and did not have it"

      {:unknown, nil} ->
        "#{member} is a member, and #{watcher} has not heard of it: neither the snapshot nor a notification has it"

      {:unknown, 0} ->
        "#{member} is a member more often than the snapshot of #{watcher} has it"

      {:unknown, n} ->
        "#{member} is a member, and the last that #{watcher} heard of it is notification #{n}, after which it does not have it"

      {:stale, 0} ->
        "#{watcher} has #{member} from its snapshot, and it is no member: no notification says that it left"

      {:stale, n} ->
        "#{watcher} has #{member} since notification #{n}, and it is no member: no notification after that says that it left"

      # (here the two lists)
      {:order, _} ->
        "#{watcher} has the members in the order #{short(n)}, and it is #{member}"
    end
  end

  defp orphan_text({:rec, %{"t" => [_orphan, {:rec, %{"p" => pid}}]}}, trace) do
    "#{Value.pid(pid)}#{since_step(trace, pid, true, "started")} is alive and no owner has it as a child"
  end

  defp orphan_text({:rec, %{"t" => [_dead, owner, {:rec, %{"p" => pid}}]}}, trace) do
    "#{short(owner)} has the child #{Value.pid(pid)}, which is dead#{since_step(trace, pid, false, "it ended")}"
  end

  defp since_step(trace, pid, alive?, how) do
    trace
    |> Enum.reverse()
    |> Enum.take_while(&(Value.get(Value.get(&1.vars["status"], pid), "alive") == alive?))
    |> List.last()
    |> case do
      nil -> ""
      %{n: n} -> " (#{how} in step #{n - 1})"
    end
  end

  # What the view had in the last state of the trace, for the reason of a
  # law with arguments: `result` of the clients (and of what has ended),
  # `state` of the servers. (No trace: the law is false in the initial
  # state, which the result does not have.)
  defp seen([], _scenario), do: ""

  defp seen(trace, scenario) do
    vars = List.last(trace).vars
    at = fn var, name -> Value.get(vars[var], {:mv, to_string(name)}) end
    clients = Keyword.keys(scenario.clients)
    servers = Keyword.keys(scenario.servers) ++ Keyword.keys(scenario.statems)

    ended = fn name ->
      cond do
        Value.get(at.("frame", name), "pc") == "done" ->
          "{:ok, #{short(at.("result", name), 300)}}"

        Value.get(at.("status", name), "alive") ->
          ":running"

        true ->
          "{:exit, #{short(Value.get(at.("status", name), "reason"), 300)}}"
      end
    end

    state = fn name ->
      case at.("st", name) do
        {:rec, %{"a" => "$none"}} -> "nil"
        value -> short(value, 300)
      end
    end

    results =
      for name <- clients ++ servers,
          text = ended.(name),
          name in clients or text != ":running",
          do: "#{name}: #{text}"

    states = for name <- servers, do: "#{name}: #{state.(name)}"

    fields =
      for {field, [_ | _] = values} <- [result: results, state: states],
          do: "#{field}: %{#{Enum.join(values, ", ")}}"

    "; the view had #{Enum.join(fields, ", ")}"
  end

  defp random_stats(%{search: {:random, opts}}), do: Map.new(opts)
  defp random_stats(_scenario), do: %{}

  defp random_text(%{search: {:random, opts}}),
    do: "#{opts[:runs]} random runs of at most #{opts[:depth]} steps (seed #{opts[:seed]})"

  # A random search that ran all its runs without a violation: never a
  # pass. Vacuous, as for a pass, when no run reached a successful end
  # (GlaSuccessProbe, which a random search always has, prints it).
  defp no_violation_found(result, out, scenario) do
    lines = String.split(out.raw, ~r/\r?\n/)

    if ~s("GLA_SUCCESS_REACHED") in lines do
      %{
        result
        | kind: :no_violation_found,
          exhaustive: false,
          limits:
            [
              "a random search sees only the runs it made: a violation in any other run is not excluded"
            ] ++
              search_limits(lines, scenario) ++
              if(observation(scenario),
                do: ["terminal observations are not collected by a random search"],
                else: []
              ) ++
              if(scenario.workers != 1,
                do: [
                  "with #{scenario.workers} TLC workers the runs depend on the timing of the threads: the seed alone does not make them again"
                ],
                else: []
              )
      }
    else
      %{
        result
        | kind: :inconclusive,
          exhaustive: false,
          reason:
            "vacuous: none of the #{random_text(scenario)} reached a successful terminal state (a larger depth: may let the runs finish)"
      }
    end
  end

  # Both the main search and the search for observations after a
  # counterexample can finish normally while leaving runs unexplored.
  defp search_limits(lines, scenario) do
    Scenario.ets_select_limits(scenario) ++
      if(~s("GLA_TIMER_CUT") in lines,
        do: [timer_text(scenario, scenario.bounds.max_timer_fires)],
        else: []
      ) ++
      if(~s("GLA_ETS_BATCH") in lines,
        do: [
          "several uses of shared tables ran as one step (inside a closure a library function calls), or the step had a lookup of a name in such a closure: what other processes could do between them was not explored"
        ],
        else: []
      ) ++
      if(~s("GLA_CALL_CUT") in lines,
        do: [
          "the budget of call timeouts (max_call_timeouts: #{scenario.bounds.max_call_timeouts}) was used up while a call with a timeout was waiting"
        ],
        else: []
      )
  end

  defp timer_text(%{bounds: %{max_timer_fires: 0}}, _fired),
    do: "timers never fire in this scenario (max_timer_fires: 0), a timer was pending"

  defp timer_text(_scenario, fired),
    do: "the timer budget (max_timer_fires: #{fired}) was used up with a timer still pending"

  # ------------------------------------------------------------------
  # Properties written in Elixir, and the checks asked for by name.

  # What a finished run is reported with, as TLA+: the property module's
  # TerminalObs, an Elixir function of the view, or (for :one_outcome
  # alone) what every client ended with and every server's state.
  defp observation(scenario) do
    props = Scenario.elixir_props(scenario)

    cond do
      scenario.observe == true -> true
      is_tuple(scenario.observe) -> "GlaPV#{length(props)}.val"
      :one_outcome in scenario.checks -> "GlaDefaultObs"
      true -> nil
    end
  end

  @doc false
  # The atoms the view is made of (the compiler has to have seen them).
  def view_atoms(scenario) do
    if Scenario.elixir_props(scenario) == [] and :one_outcome not in scenario.checks,
      do: [],
      else:
        [
          :state,
          :result,
          :alive,
          :messages,
          :finished,
          :connected,
          :links,
          :down,
          :pids,
          :started,
          :history,
          :start,
          :ok,
          :exit,
          :running,
          :cast,
          :call
        ] ++
          [:system, true, false, nil] ++
          named(scenario) ++
          Keyword.keys(resource_fields(scenario)) ++
          if(calls?(scenario),
            do: [:gla_calls, :gla_owed, :taken, :answered, :given_up],
            else: []
          ) ++
          if(operations?(scenario),
            do:
              [:gla_operation, :gla_left, :gla_completed, :gla_stale, :lost, :names, :tables] ++
                GlaPlus.Operation.kinds(),
            else: []
          ) ++
          if(owners?(scenario), do: [:registered, :states, :tables, :gla_busy], else: []) ++
          if(members?(scenario), do: [:gla_settled], else: [])
  end

  # Only project these resources for clients selected by a cleanup law.
  # As in read_timer, a timer already fired or cancelled is not pending.
  defp resource_fields(scenario) do
    requests =
      for {_, GlaPlus.Laws.Distributed, law, [name, resources]} <- Scenario.elixir_props(scenario),
          law in [:cleanup_on_return, :resources_in_use],
          resource <- resources,
          do: {resource, name}

    for {resource, field, test} <- [
          {:monitors, :gla_monitors, &"GlaBool(\\E m \\in sys.mons : m.by = #{&1})"},
          {:timers, :gla_timers,
           &"GlaBool(\\E t \\in sys.timers : t.ref[1] = #{&1} /\\ ~t.gone /\\ ~t.done /\\ ~t.fly /\\ TimerHas(t))"}
        ],
        names = Enum.uniq(Keyword.get_values(requests, resource)),
        names != [],
        do: {field, tla_map(names, test)}
  end

  # Whether the scenario has a law of operations (GlaPlus.Operation), for
  # which the model has the variables of priv/tla/GlaOperations.inc, and
  # whether it has no_stale_routing/2 and those of GlaRoutes.inc.
  defp operations?(scenario),
    do: Enum.any?(Scenario.elixir_props(scenario), &(elem(&1, 1) == GlaPlus.Operation))

  defp routes?(scenario), do: owners_index(scenario) != nil

  # Whether the view has what a law of owners and their workers looks at
  # (priv/tla/GlaOwners.inc), including dynamically started pools.
  defp owners?(scenario) do
    Enum.any?(
      Scenario.elixir_props(scenario),
      &match?(
        {_, GlaPlus.Laws.Distributed, law, _}
        when law in [:no_orphan_workers, :covers_workers, :bounded_concurrency],
        &1
      )
    ) or members?(scenario)
  end

  # ... or a law of what watchers are told of a membership, which asks for
  # more (priv/tla/GlaMembers.inc).
  defp members?(scenario) do
    Enum.any?(
      Scenario.elixir_props(scenario),
      &match?(
        {_, GlaPlus.Laws.Distributed, law, _}
        when law in [:membership_consistent, :covers_membership],
        &1
      )
    )
  end

  defp owners_text(scenario) do
    if owners?(scenario),
      do:
        File.read!(Path.join(RunDir.priv(), "tla/GlaOwners.inc")) <>
          if(members?(scenario),
            do: File.read!(Path.join(RunDir.priv(), "tla/GlaMembers.inc")),
            else: ""
          ),
      else: ""
  end

  # (the function that says who owns what, among the functions of the view)
  defp owners_index(scenario) do
    case Enum.find_index(Scenario.elixir_props(scenario), &(elem(&1, 0) == :owners)) do
      nil -> nil
      i -> i + 1
    end
  end

  # What GlaPlus.Operation needs before the view, and after the functions.
  defp marks_text(scenario) do
    if operations?(scenario) do
      File.read!(Path.join(RunDir.priv(), "tla/GlaOperations.inc")) <>
        if routes?(scenario) do
          given = Enum.map_join(scenario.registered, ", ", &"<<#{atom(&1)}, #{&1}>>")
          "GlaGivenNames == {#{given}}\n" <> hd(routes_text())
        else
          ""
        end
    else
      ""
    end
  end

  defp marked_text(scenario) do
    next =
      cond do
        Scenario.random?(scenario) -> "GlaSimNext(0)"
        calls?(scenario) -> "GlaOwedStep"
        true -> "Next"
      end

    init = if calls?(scenario), do: "GlaOwedInit", else: "Init"

    cond do
      not operations?(scenario) ->
        ""

      routes?(scenario) ->
        pv = "GlaPV#{owners_index(scenario)}"

        """
        \\* (one element: TLC works out the function once)
        GlaOwnersNow == CHOOSE gla_x \\in {IF halt = <<>> /\\ gla_v.tag = "ret" /\\ GlaOwnersOk(gla_v.val) THEN {<<x.t[1], PidOf(x.t[2])>> : x \\in {gla_v.val.l[i] : i \\in 1..Len(gla_v.val.l)}} ELSE {} : gla_v \\in {#{pv}}} : TRUE
        #{List.last(routes_text())}
        GlaMarkedInit == #{init} /\\ GlaOpsInit /\\ GlaRoutesInit
        GlaMarkedStep == #{next} /\\ GlaOpsAfter /\\ GlaRoutesAfter
        GlaMarkedView == <<view, gla_ops, gla_owned, gla_routes, gla_stale>>
        """

      true ->
        """
        GlaMarkedInit == #{init} /\\ GlaOpsInit
        GlaMarkedStep == #{next} /\\ GlaOpsAfter
        GlaMarkedView == <<view, gla_ops>>
        """
    end
  end

  defp routes_text do
    Path.join(RunDir.priv(), "tla/GlaRoutes.inc")
    |> File.read!()
    |> String.split(~r/^.*-- after the view --.*\n/m)
  end

  # Whether the view has what each process is waiting for, and the model the
  # variable gla_owed (priv/tla/GlaOwed.inc): only the law
  # GlaPlus.Laws.answered/1 asks for them.
  defp calls?(scenario), do: owed_pairs(scenario) != []

  # The pairs of that law, {server, caller}.
  defp owed_pairs(scenario) do
    for(
      {_, GlaPlus.Laws.Distributed, f, [server, caller]} when f in [:call_taken, :call_answered] <-
        Scenario.elixir_props(scenario),
      do: {server, caller}
    )
    |> Enum.uniq()
  end

  defp owed_text(scenario) do
    case owed_pairs(scenario) do
      [] ->
        ""

      pairs ->
        "GlaOwedPairs == {#{Enum.map_join(pairs, ", ", fn {s, c} -> "<<#{s}, #{c}>>" end)}}\n" <>
          File.read!(Path.join(RunDir.priv(), "tla/GlaOwed.inc"))
    end
  end

  # {server, caller} => whether the server owes the caller an answer.
  defp owed_view(scenario) do
    pairs =
      for {s, c} <- owed_pairs(scenario),
          do: {"TTup(<<#{atom(s)}, #{atom(c)}>>)", "GlaBool(gla_owed[<<#{s}, #{c}>>] # <<>>)"}

    "TMap([gla_x \\in {#{Enum.map_join(pairs, ", ", &elem(&1, 0))}} |-> CASE " <>
      Enum.map_join(pairs, " [] ", fn {key, value} -> "gla_x = #{key} -> #{value}" end) <> "])"
  end

  # A law as it is reported: the function and its arity, the view counted.
  defp prop_name({_kind, mod, fun, args}), do: "#{inspect(mod)}.#{fun}/#{1 + length(args)}"

  # Whether the run has ended in the state in which the invariant
  # GlaElixir<i> is false, as the model printed it there. Two workers can
  # each find such a state, and the trace is of one of them: when they do
  # not say the same, it is not known.
  defp finished(raw, i) do
    case Regex.scan(~r/<<\s*"GLA_FINISHED",\s*#{i},\s*(TRUE|FALSE)\s*>>/, raw)
         |> Enum.map(&List.last/1)
         |> Enum.uniq() do
      ["TRUE"] -> true
      ["FALSE"] -> false
      _ -> nil
    end
  end

  # The modules in what a law is given: the M of every {M, :function}
  # whose module there is.
  defp named_mods({m, f}, ebin)
       when is_atom(m) and is_atom(f) and m not in [nil, true, false, :pid] do
    if Loader.beam(m, ebin) != :error, do: [m], else: []
  end

  defp named_mods(t, ebin) when is_tuple(t), do: named_mods(Tuple.to_list(t), ebin)
  defp named_mods([h | t], ebin), do: named_mods(h, ebin) ++ named_mods(t, ebin)
  defp named_mods(_, _ebin), do: []

  defp named(scenario),
    do:
      Keyword.keys(scenario.servers) ++
        Keyword.keys(scenario.statems) ++ Keyword.keys(scenario.clients)

  defp atom(a), do: "TAtom(#{Compiler.str(Atom.to_string(a))})"

  defp links_view(scenario) do
    names = Enum.sort(Keyword.keys(scenario.nodes))
    pairs = for a <- names, b <- names, a < b, do: "TTup(<<#{atom(a)}, #{atom(b)}>>)"

    if pairs == [],
      do: "Nil",
      else:
        "TList(SelectSeq(<<#{Enum.join(pairs, ", ")}>>, LAMBDA x : {Elem(x, 1), Elem(x, 2)} \\in sys.conn))"
  end

  defp down_view(scenario) do
    names = Enum.sort(Keyword.keys(scenario.nodes))

    if names == [],
      do: "Nil",
      else:
        "TList(SelectSeq(<<#{Enum.map_join(names, ", ", &atom/1)}>>, LAMBDA x : x \\in sys.down))"
  end

  defp tla_map([], _value), do: "EmptyMap"

  defp tla_map(names, value) do
    "TMap([glaN \\in {#{Enum.map_join(names, ", ", &atom/1)}} |-> CASE " <>
      Enum.map_join(names, " [] ", fn n -> "glaN = #{atom(n)} -> #{value.(n)}" end) <> "])"
  end

  # Definitions the root module adds: the view and the Elixir functions
  # of it, the checks.
  defp extra(scenario) do
    props = Scenario.elixir_props(scenario)
    all = named(scenario)
    with_state = Keyword.keys(scenario.servers) ++ Keyword.keys(scenario.statems)

    view =
      if props == [] do
        ""
      else
        fields =
          [
            state: tla_map(with_state, &"GlaStateOf(#{&1})"),
            result: tla_map(all, &"GlaResultOf(#{&1})"),
            alive: tla_map(all, &"GlaBool(Alive(#{&1}))"),
            messages:
              tla_map(all, &"TList([i \\in 1..Len(mbox[#{&1}]) |-> GlaMessage(mbox[#{&1}][i])])"),
            finished: "GlaBool(Ended)",
            # (one node is connected to itself)
            # (with three nodes: every node to every other)
            connected: "GlaBool(FullyLinked(sys))",
            # the links that are there, as pairs of nodes
            links: links_view(scenario),
            # the nodes that are stopped
            down: down_view(scenario),
            # the pid of every process of the scenario
            pids: tla_map(all, &"TPid(#{&1})"),
            # the processes started during the run, in the order they were
            # started: {pid, alive?}
            started: "GlaStarted"
          ] ++
            resource_fields(scenario) ++
            if(scenario.lifecycle, do: [history: "TList(lifecycle)"], else: []) ++
            if(calls?(scenario),
              do: [
                gla_calls: tla_map(all, &"GlaCallOf(#{&1})"),
                gla_owed: owed_view(scenario)
              ],
              else: []
            ) ++
            if(operations?(scenario),
              do: [gla_left: "GlaOpLeft", gla_completed: "GlaOpCompleted"],
              else: []
            ) ++
            if(routes?(scenario),
              do: [gla_stale: "GlaStaleSeen", names: "GlaRouteNames"],
              else: []
            ) ++
            cond do
              owners?(scenario) ->
                [
                  registered: "GlaOwnerNames",
                  states: "GlaOwnerStates",
                  gla_busy: "GlaOwnerBusy",
                  tables: "GlaOwnerTables"
                ] ++
                  if(members?(scenario),
                    do: [gla_settled: "GlaBool(GlaMembersSettled)"],
                    else: []
                  )

              routes?(scenario) ->
                [tables: "GlaRouteTables"]

              true ->
                []
            end

        owed_text(scenario) <>
          """
          GlaBool(b) == IF b THEN TAtom("true") ELSE TAtom("false")
          GlaStateOf(p) == IF st[p] = NoneT THEN TAtom("nil") ELSE st[p]
          GlaStarted == LET gla_ix == SelectSeq([i \\in 1..Len(Spares) |-> i], LAMBDA i : ~Unborn(Spares[i])) IN TList([j \\in 1..Len(gla_ix) |-> TTup(<<TPid(Spares[gla_ix[j]]), GlaBool(Alive(Spares[gla_ix[j]]))>>)])
          GlaMessage(m) == CASE m.k = "info" -> m.msg [] m.k = "cast" -> TTup(<<TAtom("cast"), m.req>>) [] m.k = "call" -> TTup(<<TAtom("call"), m.req>>) [] m.k \\in {"reply", "event"} -> AsTerm(m) [] OTHER -> TAtom("system")
          #{marks_text(scenario)}#{owners_text(scenario)}GlaView == TMap([glaK \\in {#{Enum.map_join(Keyword.keys(fields), ", ", &atom/1)}} |-> CASE #{Enum.map_join(fields, " [] ", fn {k, v} -> "glaK = #{atom(k)} -> #{v}" end)}])
          """ <>
          (props
           |> Enum.with_index(1)
           # (a law refers to its :told, which has to come first)
           |> Enum.sort_by(&(elem(elem(&1, 0), 0) != :told))
           |> Enum.map_join("", fn
             {{kind, _mod, _fun, _args}, i} when kind in [:cover, :cover_finally] ->
               cover_text(kind, i)

             {{:eventually, _mod, _fun, _args}, i} ->
               cover_text(:cover, i) <> eventually_text(i)

             {{:leads_from, _mod, _fun, _args}, i} ->
               cover_text(:cover, i)

             {{:leads_to, _mod, _fun, _args}, i} ->
               cover_text(:cover, i) <> leads_to_text(i - 1)

             {{kind, _mod, _fun, _args}, i} when kind in [:compared, :compared_at_end] ->
               compared_text(kind, i)

             # (asked where the law is false, and nowhere else)
             {{:told, _mod, _fun, _args}, i} ->
               pv_def(i)

             {{kind, mod, fun, args}, i} ->
               at =
                 if kind in [:always, :map, :owners],
                   do: "halt # <<>>",
                   else: "halt # <<>> \\/ ~Ended"

               good =
                 cond do
                   kind in [:observe, :map] ->
                     "GlaPV#{i}.tag = \"ret\""

                   kind == :owners ->
                     "(\\E gla_v \\in {GlaPV#{i}} : gla_v.tag = \"ret\" /\\ GlaOwnersOk(gla_v.val))"

                   true ->
                     "(GlaPV#{i}.tag = \"ret\" /\\ GlaPV#{i}.val \\in {TAtom(\"true\"), TAtom(\"false\")})"
                 end

               # (an invariant that is false says whether the run has ended
               # there: the view's `finished`, for GlaPlus.Replay)
               ended = if kind == :always, do: " \\/ ~PrintT(<<\"GLA_FINISHED\", #{i}, Ended>>)"

               # (one of an operation says what the view had of it)
               told =
                 if mod == GlaPlus.Operation and kind in [:always, :finally],
                   do:
                     " \\/ ~PrintT(<<\"GLA_MARKED\", <<gla_ops, GlaOpLeft#{if routes?(scenario), do: ", GlaStaleSeen"}>>>>)"

               # (and one of owners whom it found: the next function of the view)
               found =
                 if kind in [:always, :finally] and mod == GlaPlus.Laws.Distributed and
                      Scenario.told(fun) != nil,
                    do:
                      " \\/ ~PrintT(<<\"GLA_ORPHANS\", GlaPV#{1 + Enum.find_index(props, &(&1 == {:told, mod, Scenario.told(fun), args}))}.val>>)"

               pv_def(i) <>
                 """
                 GlaPropOk#{i} == #{at} \\/ #{good} \\/ ~PrintT(<<"GLA_PROP", GlaPV#{i}>>)
                 GlaElixir#{i} == #{at} \\/ GlaPV#{i}.tag # "ret" \\/ GlaPV#{i}.val = TAtom("true")#{told}#{found}#{ended}
                 """
           end))
      end

    # (a run has ended: nothing is left to do and no timer can still fire;
    # for the timers that are left, the moment before they would)
    ended = "(halt = <<>> /\\ Ended) =>"
    quiet = "(halt = <<>> /\\ Terminal /\\ Settled) =>"
    first_map = Enum.find_index(props, &(elem(&1, 0) == :map))

    refinements =
      abstract_specs(scenario)
      |> Enum.with_index(1)
      |> Enum.map_join("", fn {a, i} ->
        with_text =
          Enum.map_join(a.substitutions, ", ", fn
            {name, {:variable, k}} ->
              pv = "GlaPV#{first_map + k + 1}"
              "#{name} <- IF #{pv}.tag = \"ret\" THEN GlaPlain(#{pv}.val) ELSE \"gla_undefined\""

            {name, {:constant, text}} ->
              "#{name} <- #{text}"
          end)

        "GlaAbs#{i} == INSTANCE #{a.module} WITH #{with_text}\nGlaRefines#{i} == GlaAbs#{i}!Spec\n" <>
          Enum.map_join(a.invariants, "", &"GlaAbsInv#{i}_#{&1} == GlaAbs#{i}!#{&1}\n")
      end)

    plain =
      if scenario.refines == [] do
        ""
      else
        """
        \\* A list and a tuple both cross as a sequence. Check pairs before
        \\* constructing a function domain: TLC cannot compare unlike types.
        RECURSIVE GlaPlain(_), GlaKeysComparable(_, _)
        GlaKeysComparable(a, b) ==
          IF a = b THEN TRUE
          ELSE IF IsInt(a) THEN IsInt(b)
          ELSE IF IsBool(a) THEN IsBool(b)
          ELSE IF IsAtom(a) THEN IsAtom(b) /\\ ~IsBool(b)
          ELSE IF (IsList(a) \\/ IsTuple(a)) /\\ (IsList(b) \\/ IsTuple(b))
          THEN LET x == IF IsList(a) THEN a.l ELSE a.t
                   y == IF IsList(b) THEN b.l ELSE b.t
               IN \\A i \\in DOMAIN x \\cap DOMAIN y : GlaKeysComparable(x[i], y[i])
          ELSE FALSE
        GlaPlain(x) ==
          IF IsInt(x) THEN IntOf(x)
          ELSE IF IsBool(x) THEN x = True
          ELSE IF IsAtom(x) THEN x.a
          ELSE IF IsList(x) THEN [i \\in DOMAIN x.l |-> GlaPlain(x.l[i])]
          ELSE IF IsTuple(x) THEN [i \\in DOMAIN x.t |-> GlaPlain(x.t[i])]
          ELSE IF IsMap(x)
          THEN LET keys == DOMAIN x.m
                   gla_safe == \\A a, b \\in keys : a = b \\/ (GlaKeysComparable(a, b) /\\ GlaPlain(a) # GlaPlain(b))
               IN IF gla_safe THEN [k \\in {GlaPlain(key) : key \\in keys} |->
                                     GlaPlain(x.m[CHOOSE key \\in keys : GlaPlain(key) = k])]
                  ELSE Assert(FALSE, "GLA_UNSUPPORTED refinement map keys have incompatible or identical plain TLA+ representations")
          ELSE x
        """
      end

    """
    GlaResultOf(p) == IF Done(p) THEN TTup(<<TAtom("ok"), Result(p)>>) ELSE IF Alive(p) THEN TAtom("running") ELSE TTup(<<TAtom("exit"), status[p].reason>>)
    """ <>
      view <>
      marked_text(scenario) <>
      cover_init(scenario) <>
      if(by_views?(scenario), do: "GlaSmall == TLCGet(\"distinct\") < #{small()}\n", else: "") <>
      plain <>
      refinements <>
      """
      GlaDefaultObs == #{tla_map(all, fn n -> if n in with_state, do: "(IF Alive(#{n}) THEN TTup(<<TAtom(\"running\"), st[#{n}]>>) ELSE GlaResultOf(#{n}))", else: "GlaResultOf(#{n})" end)}
      GlaCheck_no_stray_messages == #{ended} \\A p \\in Procs : mbox[p] = <<>>
      GlaCheck_no_leftover_processes == #{ended} \\A p \\in SpareSet : ~Alive(p)
      GlaCheck_no_leftover_monitors == #{ended} \\A m \\in sys.mons : ~Alive(m.by)
      GlaCheck_no_leftover_locks == #{ended} sys.gl = {}
      GlaCheck_no_leftover_timers == #{quiet} \\A t \\in sys.timers : ~LiveTimer(t)
      GlaCheck_no_unexpected_messages == ~(halt = <<>> /\\ last.act = "recv" /\\ last.loc = "use GenServer default" /\\ last.out[1] = "ret")
      RECURSIVE GlaDeadPid(_)
      GlaDeadPid(v) == (IsPid(v) /\\ PidOf(v) \\in Procs /\\ ~Alive(PidOf(v))) \\/ (IsTuple(v) /\\ \\E i \\in 1..Len(v.t) : GlaDeadPid(v.t[i])) \\/ (IsList(v) /\\ \\E i \\in 1..Len(v.l) : GlaDeadPid(v.l[i])) \\/ (IsImp(v) /\\ (GlaDeadPid(v.it) \\/ \\E i \\in 1..Len(v.il) : GlaDeadPid(v.il[i]))) \\/ (IsMap(v) /\\ \\E k \\in DOMAIN v.m : GlaDeadPid(k) \\/ GlaDeadPid(v.m[k])) \\/ (IsFun(v) /\\ \\E i \\in 1..Len(v.f[3]) : GlaDeadPid(v.f[3][i]))
      #{supervision_checks(scenario, ended)}
      GlaCheck_no_dead_pids_in_state == #{ended} \\A p \\in Procs : (Alive(p) /\\ st[p] # NoneT) => ~GlaDeadPid(st[p])
      \\* (the same search for the pids of a given set of processes; the rows
      \\* of the ETS tables a process owns)
      RECURSIVE GlaHoldsPid(_, _)
      GlaHoldsPid(v, gla_ps) == (IsPid(v) /\\ PidOf(v) \\in gla_ps) \\/ (IsTuple(v) /\\ \\E i \\in 1..Len(v.t) : GlaHoldsPid(v.t[i], gla_ps)) \\/ (IsList(v) /\\ \\E i \\in 1..Len(v.l) : GlaHoldsPid(v.l[i], gla_ps)) \\/ (IsImp(v) /\\ (GlaHoldsPid(v.it, gla_ps) \\/ \\E i \\in 1..Len(v.il) : GlaHoldsPid(v.il[i], gla_ps))) \\/ (IsMap(v) /\\ \\E k \\in DOMAIN v.m : GlaHoldsPid(k, gla_ps) \\/ GlaHoldsPid(v.m[k], gla_ps)) \\/ (IsFun(v) /\\ \\E i \\in 1..Len(v.f[3]) : GlaHoldsPid(v.f[3][i], gla_ps))
      GlaRowHoldsPid(p, gla_ps) == \\E t \\in DOMAIN heap[p].tabs : \\E i \\in 1..Len(heap[p].tabs[t].objs) : GlaHoldsPid(heap[p].tabs[t].objs[i], gla_ps)
      GlaCheck_no_dead_pids_in_tables == #{ended} LET gla_dead == {q \\in Procs : ~Alive(q)} IN \\A p \\in Procs : Alive(p) => ~GlaRowHoldsPid(p, gla_dead)
      GlaCheck_no_stale_incarnation == #{ended} LET gla_gone == {q \\in Procs : Downed(q)} IN \\A p \\in Procs : Alive(p) => (~GlaRowHoldsPid(p, gla_gone) /\\ (st[p] = NoneT \\/ ~GlaHoldsPid(st[p], gla_gone)))
      """ <> last_view_text(scenario)
  end

  # The value of the i-th Elixir function of the view.
  # Via2 keeps TLC's startup level check out of the compiled property,
  # as Via5 does for Step in GlaKernel.
  # (Settle: a helper the compiler wrote as process code called through a
  # return frame returns into the function here, as it does in a step of
  # a process; without it the helper's value was taken for the function's.
  # One that raises does not return, and is reported as what it raised)
  defp pv_def(i) do
    """
    GlaPV#{i} == LET gla_p == CHOOSE p \\in Procs : TRUE
                     gla_s == Settle(gla_p, Via2(GlaProp#{i}, gla_p, GlaView), <<>>)
                 IN IF gla_s.stk = <<>> \\/ gla_s.o.tag = "exit" THEN gla_s.o ELSE [tag |-> "frames"]
    """
  end

  # An entry of cover: (any state) or cover_finally: (an end of a run).
  # GlaPropOk: as for a law, anything but true or false stops the check
  # (GLA_PROP says what it was), in every state it is asked in, also
  # after the entry was reached; the first state in which it is true
  # prints GLA_COVER_i, once (the TLC register 10 + i says it was
  # printed, GlaCoverInit sets it). GlaCoverNot: violated in a state
  # where it is true, for the witness run (cover_witness/3).
  defp cover_text(kind, i) do
    at = if kind == :cover, do: "halt # <<>>", else: "halt # <<>> \\/ ~Ended"

    pv_def(i) <>
      """
      GlaPropOk#{i} == #{at} \\/ LET gla_v == GlaPV#{i} IN IF gla_v.tag = "ret" /\\ gla_v.val \\in {TAtom("true"), TAtom("false")} THEN (TLCGet(#{10 + i}) \\/ gla_v.val = TAtom("false") \\/ (PrintT("GLA_COVER_#{i}") /\\ TLCSet(#{10 + i}, TRUE))) ELSE ~PrintT(<<"GLA_PROP", gla_v>>)
      GlaCoverNot#{i} == #{at} \\/ GlaPV#{i}.tag # "ret" \\/ GlaPV#{i}.val # TAtom("true")
      """
  end

  # What a law had to compare: each answer is printed when it is first given,
  # and none is asked for once something was compared. (The register 10 + i has
  # the answers that were printed.)
  defp compared_text(kind, i) do
    at = if kind == :compared, do: "halt # <<>>", else: "halt # <<>> \\/ ~Ended"

    pv_def(i) <>
      """
      GlaPropOk#{i} == #{at} \\/ TAtom("compared") \\in TLCGet(#{10 + i}) \\/ LET gla_v == GlaPV#{i} IN IF gla_v.tag = "ret" THEN (gla_v.val \\in TLCGet(#{10 + i}) \\/ (PrintT(<<"GLA_COMPARED_#{i}", gla_v.val>>) /\\ TLCSet(#{10 + i}, TLCGet(#{10 + i}) \\cup {gla_v.val}))) ELSE ~PrintT(<<"GLA_PROP", gla_v>>)
      """
  end

  defp compared_indices(scenario) do
    for {{kind, _, _, _}, i} when kind in [:compared, :compared_at_end] <-
          Enum.with_index(Scenario.elixir_props(scenario), 1),
        do: i
  end

  # An entry of eventually: (the kernel's GlaFair says which runs are
  # fair). A run that a bound cuts off is no counterexample: one that is
  # halted, and one in which a budget stays used up with somebody waiting.
  # The predicate is asked as a cover entry is too, so that anything but
  # true or false stops the check, and a pass is known to have seen it.
  defp eventually_text(i) do
    """
    GlaHolds#{i} == halt # <<>> \\/ (GlaPV#{i}.tag = "ret" /\\ GlaPV#{i}.val = TAtom("true"))
    GlaEventually#{i} == GlaFair(0) => (<>GlaHolds#{i} \\/ <>[]GlaCutOff)
    """
  end

  defp eventually_indices(scenario) do
    for {{:eventually, _, _, _}, i} <- Enum.with_index(Scenario.elixir_props(scenario), 1), do: i
  end

  # An entry of leads_to:, the predicates i and i + 1: as eventually:, asked
  # from each state in which the first one is true.
  defp leads_to_text(i) do
    """
    GlaHeld#{i} == halt = <<>> /\\ GlaPV#{i}.tag = "ret" /\\ GlaPV#{i}.val = TAtom("true")
    GlaHolds#{i + 1} == halt # <<>> \\/ (GlaPV#{i + 1}.tag = "ret" /\\ GlaPV#{i + 1}.val = TAtom("true"))
    GlaLeadsTo#{i} == GlaFair(0) => ([](GlaHeld#{i} => <>GlaHolds#{i + 1}) \\/ <>[]GlaCutOff)
    """
  end

  # (the first predicate of each entry; the second is the next one)
  defp leads_to_indices(scenario) do
    for {{:leads_from, _, _, _}, i} <- Enum.with_index(Scenario.elixir_props(scenario), 1), do: i
  end

  # The properties of whole runs: {index, name, config}, the config being
  # that of one entry by itself (see never/3).
  defp temporal(scenario) do
    for(
      i <- eventually_indices(scenario),
      do: {i, "GlaEventually#{i}", "eventually_#{i}.cfg"}
    ) ++
      for i <- leads_to_indices(scenario), do: {i, "GlaLeadsTo#{i}", "leads_to_#{i}.cfg"}
  end

  defp temporal_configs(scenario, constants) do
    Map.new(temporal(scenario), fn {_i, name, config} ->
      {config, cfg(scenario, constants, [], [name], deadlock: false, view: false)}
    end)
  end

  # A check with `eventually:` or `leads_to:` keeps `last`, what the step to
  # a state was, in the states: two to four times as many as without. From
  # @small states on the check is done again with the states of the other
  # checks, GlaLive.tla (priv/tla/GlaLive.inc says why that is the same). Not
  # with something in the scenario that can read `last` itself.
  @small 2000
  # (the tests have another number)
  defp small, do: Application.get_env(:gla_plus, :liveness_states, @small)

  defp by_views?(scenario) do
    temporal(scenario) != [] and not operations?(scenario) and scenario.properties == [] and
      scenario.refines == [] and
      scenario.props == nil and not reads_last?(scenario) and
      :no_unexpected_messages not in scenario.checks
  end

  defp by_views(scenario, constants) do
    if by_views?(scenario) do
      # (the value of gla_open at the start, and after a state)
      open =
        for(i <- eventually_indices(scenario), do: {i, "TRUE", "gla_open[#{i}]"}) ++
          for i <- leads_to_indices(scenario),
              do: {i, "FALSE", "(gla_open[#{i}] \\/ GlaHeld#{i})"}

      holds =
        Map.new(eventually_indices(scenario), &{&1, &1})
        |> Map.merge(Map.new(leads_to_indices(scenario), &{&1, &1 + 1}))

      calls =
        if calls?(scenario),
          do: Enum.map_join(named(scenario), ", ", &"GlaCallOf(#{&1})") <> ", gla_owed",
          else: ""

      text = """
      ------------------------------ MODULE GlaLive ------------------------------
      EXTENDS MC
      VARIABLES gla_open, gla_no
      GlaOpenNext == #{Enum.map_join(open, " @@ ", fn {i, _, was} -> "#{i} :> (#{was} /\\ ~GlaHolds#{holds[i]})" end)}
      GlaCallsSeen == <<#{calls}>>
      GlaLiveStep == #{if calls?(scenario), do: "GlaOwedStep", else: "Next"}
      #{File.read!(Path.join(RunDir.priv(), "tla/GlaLive.inc"))}
      GlaLiveInit == GlaCoverInit /\\ TLCSet(5, GlaNoSteps) /\\ TLCSet(6, GlaNoAnswer) /\\ gla_no = 0 /\\ gla_open = (#{Enum.map_join(open, " @@ ", fn {i, first, _} -> "#{i} :> #{first}" end)})
      #{Enum.map_join(open, "\n", fn {i, _, _} -> "GlaLive#{i} == GlaLiveFair(0) => ([]<>~GlaOpen(#{i}) \\/ <>[]GlaCutOff)" end)}
      =============================================================================
      """

      %{
        "GlaLive.tla" => text,
        "live.cfg" =>
          cfg(
            scenario,
            constants,
            generic(scenario) ++ invariants(scenario),
            Enum.map(open, fn {i, _, _} -> "GlaLive#{i}" end),
            init: "GlaLiveInit",
            next: "GlaLiveNext",
            view: "GlaLiveView"
          )
      }
    else
      %{}
    end
  end

  # The number of states was too large for the check with `last` (GlaSmall).
  defp many_states(%{outcome: {:invariant, "GlaSmall"}}, dir, scenario) do
    out = tlc(dir, "live.cfg", scenario, "GlaLive.tla")

    case out.outcome do
      {:property, _} ->
        case Enum.find_value(temporal(scenario), &along(&1, out, dir, scenario)) do
          nil ->
            message = "a counterexample of eventually: or leads_to: was not found a second time"
            %{out | outcome: {:error, message}}

          found ->
            %{out | entry: found}
        end

      _ ->
        out
    end
  end

  defp many_states(out, _dir, _scenario), do: out

  # The run that was found names one of the steps between two of its states,
  # and leaves out those that lead back to a state. The whole run is found by
  # the check with `last`, which here goes to the states of that run only.
  # What could be done instead is asked in each of them as always (GlaFair).
  defp along({i, _name, config}, out, dir, scenario) do
    texts =
      for {n, text} <- Output.state_texts(out.raw),
          do: {n, without(text, ~w(last gla_open gla_no))}

    File.write!(Path.join(dir, "GlaAlong.tla"), """
    ------------------------------ MODULE GlaAlong ------------------------------
    EXTENDS MC, TLC, Integers, Sequences
    GlaIsSys(gla_sys) == GlaSysSeen = GlaSeenOf(gla_sys)
    #{Enum.map_join(texts, "\n", fn {n, text} -> "GlaAt#{n} ==\n" <> seen(text) end)}
    GlaOnIt == #{Enum.map_join(texts, " \\/ ", fn {n, _} -> "GlaAt#{n}" end)}
    GlaGoesOn == GlaOnIt'
    =============================================================================
    """)

    cfg = File.read!(Path.join(dir, config)) <> "ACTION_CONSTRAINT GlaGoesOn\n"
    File.write!(Path.join(dir, "along_#{i}.cfg"), cfg)
    one = tlc(dir, "along_#{i}.cfg", scenario, "GlaAlong.tla")
    if match?({:property, _}, one.outcome), do: {i, one}
  end

  # A run can come back to a state in another shape that the VIEW takes for the
  # same one (GlaSeenOf in GlaKernel.tla).
  defp seen(text) do
    Regex.replace(~r/^\/\\ sys = ((?:(?!^\/\\ ).*\n?)*)/m, text, fn _, sys ->
      "/\\ GlaIsSys(" <> String.trim_trailing(sys) <> ")\n"
    end)
  end

  # The text of a state without some of its variables.
  defp without(text, vars) do
    ~r/^\/\\ (\w+) = (?:(?!^\/\\ ).*\n?)*/m
    |> Regex.scan(text)
    |> Enum.reject(fn [_, var] -> var in vars end)
    |> Enum.map_join("", &hd/1)
  end

  # The entries that are noted when a state first makes them true.
  defp marked_indices(scenario),
    do:
      for({_, _, i} <- cover_indices(scenario), do: i) ++
        eventually_indices(scenario) ++
        Enum.flat_map(leads_to_indices(scenario), &[&1, &1 + 1]) ++
        compared_indices(scenario)

  defp cover_init(scenario) do
    case marked_indices(scenario) do
      [] ->
        ""

      marked ->
        answers = compared_indices(scenario)

        "GlaCoverInit == #{cond do
          operations?(scenario) -> "GlaMarkedInit"
          calls?(scenario) -> "GlaOwedInit"
          true -> "Init"
        end}" <>
          Enum.map_join(marked, "", fn i ->
            " /\\ TLCSet(#{10 + i}, #{if i in answers, do: "{}", else: "FALSE"})"
          end) <>
          "\n"
    end
  end

  # The entries of cover: and cover_finally:, with the index of each among
  # the Elixir functions of the view.
  defp cover_indices(scenario) do
    props = Scenario.elixir_props(scenario)
    first = Enum.find_index(props, &(elem(&1, 0) in [:cover, :cover_finally]))

    Scenario.covers(scenario)
    |> Enum.with_index(fn {name, at, _m, _f, _args}, k -> {name, at, first + k + 1} end)
  end

  defp cover_entries(scenario, status) do
    for {name, at, i} <- cover_indices(scenario),
        do: %{name: name, at: at, status: status.(i), config: "cover_#{i}.cfg"}
  end

  # The config of the run that finds a state in which an entry is true: as
  # a violation of GlaCoverNot (a random search: its runs, again). A
  # deadlock on the way is no reason to stop there.
  defp cover_configs(scenario, constants) do
    first = if Scenario.random?(scenario), do: ["GlaSimNormalize"], else: []

    Map.new(cover_indices(scenario), fn {_name, _at, i} ->
      {"cover_#{i}.cfg",
       cfg(
         scenario,
         constants,
         first ++ ["GlaCoverNot#{i}"],
         [],
         sim_next(scenario) ++ [deadlock: false]
       )}
    end)
  end

  # What the run that checked the properties says of each entry.
  defp covered(result, out, scenario) do
    lines = String.split(out.raw, ~r/\r?\n/)
    complete = out.outcome == :no_error and not Scenario.random?(scenario)

    cover =
      cover_entries(scenario, fn i ->
        cond do
          ~s("GLA_COVER_#{i}") in lines -> :reached
          complete and result.limits != [] -> :not_reached_within_bounds
          complete -> :not_reached
          true -> :not_known
        end
      end)

    missing = for %{status: s, name: name} <- cover, s != :reached, do: name

    limits =
      if result.kind == :no_violation_found and missing != [],
        do: [
          "cover: #{Enum.map_join(missing, ", ", &to_string/1)} not reached in these random runs, which says nothing of the runs that were not made"
        ],
        else: []

    %{result | cover: cover, limits: result.limits ++ limits}
  end

  # The entries of leads_to: whose first predicate was true in no state, as
  # those of a cover: that no run reached.
  defp never_held(out, scenario) do
    lines = String.split(out.raw, ~r/\r?\n/)

    for i <- leads_to_indices(scenario), ~s("GLA_COVER_#{i}") not in lines do
      {_, _, _, args} = prop = Enum.at(Scenario.elixir_props(scenario), i - 1)
      given = if args == [], do: "", else: ", given #{inspect(args)}"
      %{name: prop_name(prop) <> given, at: :leads_to}
    end
  end

  # A pass in which an entry was reached in no run is no pass.
  defp not_covered(%{kind: :pass, cover: cover} = result, never_held) do
    never_held =
      Enum.map(
        never_held,
        &Map.put(
          &1,
          :status,
          if(result.exhaustive, do: :not_reached, else: :not_reached_within_bounds)
        )
      )

    case Enum.reject(cover, &(&1.status == :reached)) ++ never_held do
      [] ->
        result

      missing ->
        bounds = Enum.any?(missing, &(&1.status == :not_reached_within_bounds))

        %{
          result
          | kind: :not_covered,
            reason:
              "no run reached " <>
                Enum.map_join(missing, ", ", &cover_label/1) <>
                if(bounds,
                  do:
                    " within the bounds (the exploration was cut: #{Enum.join(result.limits, "; ")})",
                  else: ""
                ) <>
                ": every property holds, but the runs never came to what the scenario is about"
        }
    end
  end

  defp not_covered(result, _never_held), do: result

  # A pass of a law that never had anything to check (Scenario.elixir_props/1,
  # `:compared`) is none either: vacuous, and the reason says what was missing.
  defp not_compared(%{kind: kind} = result, out, scenario)
       when kind in [:pass, :not_covered, :no_violation_found] do
    texts =
      for i <- compared_indices(scenario),
          {at, _mod, probe, args} = Enum.at(Scenario.elixir_props(scenario), i - 1),
          answers =
            for({v, _} <- Output.printed(out.raw, "GLA_COMPARED_#{i}"), do: Value.to_elixir(v)),
          :compared not in answers,
          uniq: true,
          do: {nothing_text(probe), not_compared_text(probe, at, answers, args)}

    vacuous =
      "vacuous: " <>
        (texts
         |> Enum.uniq_by(&elem(&1, 0))
         |> Enum.map_join("; and ", fn {law, _} ->
           law <> ", " <> Enum.join(for({^law, text} <- texts, do: text), "; and ")
         end)) <>
        if(result.limits == [] or kind == :no_violation_found,
          do: "",
          else: " (the exploration was cut: #{Enum.join(result.limits, "; ")})"
        )

    case {texts, kind} do
      {[], _} -> result
      {_, :pass} -> %{result | kind: :not_covered, reason: vacuous}
      {_, :not_covered} -> %{result | reason: result.reason <> "; " <> vacuous}
      # (its runs are not all there are)
      {_, _} -> %{result | limits: result.limits ++ [vacuous <> " in these random runs"]}
    end
  end

  defp not_compared(result, _out, _scenario), do: result

  defp nothing_text(:membership_compared),
    do: "GlaPlus.Laws.membership_consistent/4 compared no watcher with a membership"

  defp nothing_text(:concurrency_compared),
    do: "GlaPlus.Laws.bounded_concurrency/2 saw no active operation"

  defp nothing_text(:waiters_compared), do: "GlaPlus.Laws.waiters_released/2 saw no waiter"

  defp not_compared_text(probe, at, answers, [list | _])
       when probe in [:concurrency_compared, :waiters_compared] do
    compared_where(at) <>
      ": " <>
      if(answers == [], do: "it was not asked", else: "#{fun(list)} returned [] every time")
  end

  # (in `invariants:` nearly every run has states in which something is
  # missing: what counts is the one that was nearest to a comparison)
  defp not_compared_text(:membership_compared, at, answers, args) do
    [news, members, _watchers, _ordered, _repeats, mode] = args
    nearest = Enum.filter([:no_members, :no_news, :down, :unsettled], &(&1 in answers))
    nearest = if at == :compared, do: Enum.take(nearest, 1), else: nearest

    text = fn
      :no_members ->
        "#{fun(members)} returned nil, no membership, for a watcher that had a snapshot"

      :no_news ->
        "#{fun(news)} returned nil, no snapshot, for every watcher"

      :down ->
        "the nodes of all watchers were stopped"

      :unsettled when mode != :settled ->
        "when: #{fun(mode)} was false"

      :unsettled when at == :compared ->
        "nothing was settled (a process not at rest, a message on its way, or nodes that are not linked)"

      :unsettled ->
        "nodes were still apart (Laws.ends_linked/1 asks that they are not)"
    end

    compared_where(at) <>
      ": " <>
      case nearest do
        [] -> "it was not asked"
        [one] -> text.(one)
        several -> Enum.map_join(several, "; ", &("in some " <> text.(&1)))
      end
  end

  defp compared_where(:compared), do: "in any state (invariants:)"
  defp compared_where(:compared_at_end), do: "at any end of a run (finally:)"

  defp fun({mod, fun}), do: "#{inspect(mod)}.#{fun}"

  defp cover_label(%{name: name, at: :any}), do: "#{name} (cover:, in any state)"
  defp cover_label(%{name: name, at: :end}), do: "#{name} (cover_finally:, at an end of a run)"

  defp cover_label(%{name: name, at: :leads_to}),
    do: "#{name} (leads_to:, what the other predicate has to follow)"

  @doc """
  A run of the model to a state in which the entry `name` of `cover:` or
  `cover_finally:` is true: `{:ok, trace}`, the trace as in a
  counterexample (`t:t/0`), or `{:error, reason}`.

  The check itself says which entries were reached without a trace; a
  trace costs a run of TLC more (as a search for a violation of the
  entry's negation, which stops at the first state that has it, the
  nearest one), so it is made when asked for. It needs the run's
  directory (`dir`), which a later run of the same name deletes. For a
  random search the run is TLC's simulation with the same seed.
  Options: `timeout:` (seconds, default 300) and `workers:` (default 1).
  """
  @spec cover_witness(t(), atom() | String.t(), keyword()) ::
          {:ok, [map()]} | {:error, String.t()}
  def cover_witness(%__MODULE__{} = result, name, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 300)

    case Enum.find(result.cover, &(&1.name == name)) do
      nil ->
        {:error,
         "no entry #{inspect(name)} of cover: or cover_finally:; there are #{inspect(Enum.map(result.cover, & &1.name))}"}

      %{status: status} when status != :reached ->
        {:error, "#{inspect(name)} was not reached (#{status}): there is no state to show"}

      %{config: config} ->
        if result.dir && File.exists?(Path.join(result.dir, config)) do
          sim = random_opts(%{search: result.search})

          case TLC.run(result.dir,
                 config: config,
                 timeout: timeout,
                 workers: Keyword.get(opts, :workers, 1),
                 simulate: sim
               ) do
            {:finished, raw} ->
              case Output.parse(raw) do
                %Output{outcome: {:invariant, "GlaCoverNot" <> _}, trace: trace} ->
                  {:ok, render(if(sim, do: drop_stutters(trace), else: trace))}

                %Output{outcome: other} ->
                  {:error, "TLC did not find the state: #{inspect(other)}"}
              end

            {:timeout, _raw} ->
              {:error, "TLC did not find the state within #{timeout} s"}
          end
        else
          {:error,
           "the run's directory is gone (a later run of the same name deletes it): check again, and ask before the next run of the name"}
        end
    end
  end

  # The abstract specifications of `refines:`: the module's text (a TLX
  # specification is emitted as TLA+ by TLX; a path is read), and what
  # its constants and variables are given: a variable an Elixir function
  # of the view, a constant the scenario's value, a constant that is not
  # given its own name as a string (TLX writes an atom as a constant).
  defp abstract_specs(scenario) do
    {specs, _} =
      Enum.map_reduce(scenario.refines, 0, fn {spec, opts}, k ->
        text =
          cond do
            is_binary(spec) ->
              File.read!(spec)

            Code.ensure_loaded?(TLX.Emitter.TLA) and Code.ensure_loaded?(spec) ->
              apply(TLX.Emitter.TLA, :emit, [spec])

            true ->
              raise ArgumentError,
                    "refines: #{inspect(spec)} is not the path of a .tla file, and to read it as a TLX specification the project needs the tlx package"
          end

        [_, module] = Regex.run(~r/MODULE\s+(\w+)/, text)

        declared = fn word ->
          ~r/^\s*#{word}S?\s+([^\n]+(?:,\s*\n[^\n]+)*)/m
          |> Regex.scan(text)
          |> Enum.flat_map(fn [_, names] -> String.split(names, ~r/[\s,]+/, trim: true) end)
        end

        variables = Enum.sort(opts[:variables])
        given = opts[:constants] || %{}
        names = Enum.map(variables, &to_string(elem(&1, 0)))

        case {declared.("VARIABLE") -- names, names -- declared.("VARIABLE")} do
          {[], []} ->
            :ok

          {missing, unknown} ->
            raise ArgumentError,
                  "refines: #{module} has the variables #{inspect(declared.("VARIABLE"))}; not given: #{inspect(missing)}, not in it: #{inspect(unknown)}"
        end

        substitutions =
          Enum.with_index(variables, fn {name, _}, i -> {name, {:variable, k + i}} end) ++
            for c <- declared.("CONSTANT") do
              case Enum.find(given, fn {name, _} -> to_string(name) == c end) do
                {_, value} -> {c, {:constant, plain_value(value)}}
                nil -> {c, {:constant, Compiler.str(c)}}
              end
            end

        {%{
           module: module,
           text: text,
           substitutions: substitutions,
           invariants: Enum.map(opts[:invariants] || [], &to_string/1)
         }, k + length(variables)}
      end)

    specs
  end

  defp supervision_checks(scenario, ended) do
    if Enum.any?(
         scenario.checks,
         &(&1 in [:permanent_children_alive, :restart_intensity, :supervisors_alive])
       ) do
      static = fn mod ->
        for {name, {^mod, _}} <- scenario.servers, do: to_string(name)
      end

      """
      GlaOtpSup(p) == p \\in {#{Enum.join(static.(:supervisor), ", ")}} \\/ DynMod(p) = TAtom("supervisor")
      GlaDynSup(p) == p \\in {#{Enum.join(static.(DynamicSupervisor), ", ")}} \\/ DynMod(p) = TAtom("Elixir.DynamicSupervisor")
      GlaChildUp(x) == IsPid(x) /\\ PidOf(x) \\in Procs /\\ Alive(PidOf(x))
      GlaOtpChildren(s) ==
        LET gla_specs == Elem(Elem(s, 4), 2).m
            gla_permanent(c) == Elem(c, 5) = TAtom("permanent")
            up(c) == Elem(c, 2) = TAtom("undefined") \\/ GlaChildUp(Elem(c, 2))
        IN IF Elem(s, 3) = TAtom("simple_one_for_one")
           THEN (\\E id \\in DOMAIN gla_specs : gla_permanent(gla_specs[id])) =>
                  (\\A pid \\in DOMAIN Elem(Elem(s, 5), 2).m : GlaChildUp(pid))
           ELSE \\A id \\in DOMAIN gla_specs : gla_permanent(gla_specs[id]) => up(gla_specs[id])
      GlaDynChildren(s) ==
        LET gla_cs == s.m[TAtom("children")].m
        IN \\A pid \\in DOMAIN gla_cs :
             IF IsTagged(gla_cs[pid], 2, "restarting")
             THEN Elem(Elem(gla_cs[pid], 2), 2) # TAtom("permanent")
             ELSE Elem(gla_cs[pid], 2) = TAtom("permanent") => GlaChildUp(pid)
      GlaRestartLimit(gla_times, gla_limit, gla_period) ==
        gla_times = Nil \\/ Cardinality({i \\in DOMAIN gla_times.l :
          Head(gla_times.l).i - gla_times.l[i].i <= gla_period.i}) <= gla_limit.i
      GlaCheck_permanent_children_alive == #{ended} \\A p \\in Procs :
        Alive(p) => IF GlaOtpSup(p) THEN GlaOtpChildren(st[p]) ELSE IF GlaDynSup(p) THEN GlaDynChildren(st[p]) ELSE TRUE
      GlaCheck_restart_intensity == #{ended} \\A p \\in Procs :
        Alive(p) => IF GlaOtpSup(p) THEN GlaRestartLimit(Elem(st[p], 8), Elem(st[p], 6), Elem(st[p], 7))
                    ELSE IF GlaDynSup(p) THEN GlaRestartLimit(st[p].m[TAtom("restarts")], st[p].m[TAtom("max_restarts")], st[p].m[TAtom("max_seconds")])
                    ELSE TRUE
      GlaCheck_supervisors_alive == #{ended} \\A p \\in Procs :
        (GlaOtpSup(p) \\/ GlaDynSup(p)) => (Alive(p) \\/ Unborn(p) \\/ Expected(p))
      """
    end
  end

  # A constant of an abstract specification, as TLA+: what GlaPlain
  # makes of the same Elixir value.
  defp plain_value(n) when is_integer(n), do: Integer.to_string(n)
  defp plain_value(b) when is_boolean(b), do: if(b, do: "TRUE", else: "FALSE")
  defp plain_value(a) when is_atom(a), do: Compiler.str(Atom.to_string(a))
  defp plain_value(%MapSet{} = set), do: "{" <> Enum.map_join(set, ", ", &plain_value/1) <> "}"
  defp plain_value(l) when is_list(l), do: "<<" <> Enum.map_join(l, ", ", &plain_value/1) <> ">>"

  defp plain_value(other),
    do:
      raise(
        ArgumentError,
        "refines: a constant is an integer, an atom, a list or a MapSet of them, got #{inspect(other)}"
      )

  defp invariants(scenario) do
    props = Scenario.elixir_props(scenario)

    elixir =
      props
      |> Enum.with_index(1)
      |> Enum.flat_map(fn
        {{:told, _, _, _}, _} ->
          []

        {{kind, _, _, _}, i}
        when kind in [
               :observe,
               :map,
               :owners,
               :cover,
               :cover_finally,
               :eventually,
               :leads_from,
               :leads_to,
               :compared,
               :compared_at_end
             ] ->
          ["GlaPropOk#{i}"]

        {_, i} ->
          ["GlaPropOk#{i}", "GlaElixir#{i}"]
      end)

    abstract =
      for {a, i} <- Enum.with_index(abstract_specs(scenario), 1),
          name <- a.invariants,
          do: "GlaAbsInv#{i}_#{name}"

    Enum.filter(scenario.invariants, &is_binary/1) ++
      elixir ++ abstract ++ for(c <- scenario.checks, c != :one_outcome, do: "GlaCheck_#{c}")
  end

  defp check_text("no_stray_messages"),
    do: "a run has ended and a process still has a message nobody took"

  defp check_text("no_leftover_processes"),
    do: "a run has ended and a process that was started during it is still alive"

  defp check_text("no_leftover_monitors"),
    do: "a run has ended and a living process still has a monitor"

  defp check_text("no_leftover_locks"),
    do: "a run has ended and a living process still holds a :global lock"

  defp check_text("no_leftover_timers"),
    do: "a run has ended and a timer for a living process is still pending"

  defp check_text("permanent_children_alive"),
    do: "a live supervisor records a permanent child that has not recovered"

  defp check_text("restart_intensity"),
    do: "a live supervisor recorded too many restarts in its configured period"

  defp check_text("supervisors_alive"),
    do: "a run has ended and a supervisor is dead (it gave up, or was stopped)"

  defp check_text("no_dead_pids_in_state"),
    do:
      "a run has ended and the state of a living server still holds the pid of a process that is dead"

  defp check_text("no_dead_pids_in_tables"),
    do:
      "a run has ended and a row of an ETS table of a living process still holds the pid of a process that is dead"

  defp check_text("no_stale_incarnation"),
    do:
      "a run has ended and the state of a living server, or a row of an ETS table of a living process, still holds the pid of a process that ended when its node stopped"

  defp check_text("no_unexpected_messages"),
    do:
      "a GenServer was sent a message that only the handle_info/2 that `use GenServer` adds takes (the one that logs it as unexpected)"

  defp check_text(_), do: nil

  # What the function gave instead of true or false, from what the
  # model printed about it.
  defp prop_failure(name, raw, compiled) do
    case Output.printed(raw, "GLA_PROP") do
      [{{:rec, %{"tag" => "ret", "val" => v}}, _} | _] ->
        "the property function #{name} returned #{Value.term(v)}, which is not true or false"

      [{{:rec, %{"tag" => "exit", "reason" => r}}, _} | _] ->
        "the property function #{name} raised: #{Value.term(r)}"

      [{{:rec, %{"tag" => "unsupported", "id" => id}}, _} | _] ->
        diag = Enum.find(compiled.diagnostics, &(&1.id == id))

        "the property function #{name} reaches code that is not translated: #{unsupported_text(diag)}"

      [{{:rec, %{"tag" => "frames"}}, _} | _] ->
        "the property function #{name} makes calls deeper than the bound max_stack"

      [{{:rec, %{"tag" => tag}}, _} | _] ->
        "the property function #{name} has an effect (#{tag}): a property is a function of the view and nothing else"

      _ ->
        "the property function #{name} did not return true or false"
    end
  end

  # :one_outcome: every finished run ends with the same observation. A
  # pass with more than one is a counterexample; its trace is a run that
  # ends with another observation than the first that was printed.
  defp one_outcome(%{kind: :pass, terminals: [_, _ | _]} = result, model, raw, trace?) do
    if :one_outcome in model.scenario.checks do
      trace = if trace?, do: outcome_trace(model, raw), else: []
      reason = "the finished runs end with #{length(result.terminals)} different observations"

      detail =
        if trace == [], do: "", else: "; the trace is a run that ends with another than the first"

      %{
        result
        | kind: :counterexample,
          property: "one_outcome",
          violated: %{kind: :one_outcome},
          reason: reason <> detail,
          trace: trace
      }
    else
      result
    end
  end

  defp one_outcome(result, _model, _raw, _trace?), do: result

  defp outcome_trace(
         %{dir: dir, scenario: scenario, constants: constants, extends: extends} = model,
         raw
       ) do
    # The observations may come from the liveness retry, after GlaSmall
    # stopped the original search before it saw any finished runs.
    [{_, first} | _] = Output.printed(raw, "GLA_TERMINAL")

    File.write!(
      Path.join(dir, "MC.tla"),
      RunDir.root(
        extends,
        observation(scenario),
        scenario.bounds,
        extra(scenario),
        "GlaCheck_one_outcome == (halt = <<>> /\\ Ended) => GlaObs = #{first}\n"
      )
    )

    File.write!(
      Path.join(dir, "witness.cfg"),
      cfg(
        scenario,
        constants,
        (generic(scenario) -- ["GlaTerminalProbe"]) ++ ["GlaCheck_one_outcome"]
      )
    )

    witness = follow_up(model, "witness.cfg")

    if match?({:invariant, _}, witness.outcome), do: render(witness.trace), else: []
  end

  defp follow_up(model, config) do
    input = if model.share, do: model[:input]
    tlc(model.dir, config, model.scenario, "MC.tla", input)
  end

  # Once the name servers have settled, only another explicit cut can
  # make a discarded in_sync useful. In that case collect all the ends
  # again with the original relation. Keep nothing from the first search.
  defp collect_terminals(%{scenario: scenario} = model) do
    out = follow_up(model, "outcomes.cfg")

    if out.outcome == {:invariant, "GlaNoHalt"} and
         List.last(out.trace).vars["halt"] == ["unsupported", "gn_reopen"] do
      config = cfg(scenario, model.constants, generic(scenario), [], deadlock: false)
      File.write!(Path.join(model.dir, "unpacked.cfg"), config)
      follow_up(model, "unpacked.cfg")
    else
      out
    end
  end

  defp add_terminals(result, %{dir: dir, compiled: compiled, scenario: scenario} = model) do
    out = collect_terminals(model)

    case out.outcome do
      :no_error ->
        limits = search_limits(String.split(out.raw, ~r/\r?\n/), scenario)
        %{result | terminals: out.terminals, limits: limits}

      # (further on than the counterexample: see run/1)
      {:invariant, inv} when inv in @steps_apart ->
        %{result | kind: :node_steps_apart, property: inv}

      # (what it printed until then is some of the ends: not given, a list
      # says that these are all)
      _ ->
        %{result | terminals: nil, terminals_reason: ends_stopped(out, compiled, dir, scenario)}
    end
  end

  # (what `classify` says of that search, whose trace is not the result's)
  defp ends_stopped(out, compiled, dir, scenario) do
    rendered = Process.get(:gla_rendered)
    stop = classify(%__MODULE__{search: scenario.search}, out, compiled, dir, scenario)
    if rendered, do: Process.put(:gla_rendered, rendered), else: Process.delete(:gla_rendered)

    "the search that collects them stopped: #{stop.reason || stop.property}"
  end

  # The scenario asks for the ends of the runs and there are none to give:
  # the result says so (nil alone could be a scenario that does not ask).
  defp ends_not_known(%{terminals: nil, terminals_reason: nil, kind: kind} = result, scenario)
       when kind != :node_steps_apart do
    cond do
      !observation(scenario) ->
        result

      Scenario.random?(scenario) ->
        %{result | terminals_reason: "a random search does not collect them"}

      true ->
        %{result | terminals_reason: "the check stopped before all runs were explored"}
    end
  end

  defp ends_not_known(result, _scenario), do: result

  defp unsupported_text(nil), do: "unsupported code reached"

  defp unsupported_text(d),
    do:
      "#{d.what} at #{d.loc}" <>
        if(d.stack == [], do: "", else: " (in #{Enum.join(d.stack, " <- ")})")

  defp delivery(%{nodes: []} = scenario),
    do: "delivery: one node; one mailbox per receiver, " <> local_delivery(scenario, "it")

  defp delivery(scenario), do: far_delivery(scenario)

  # When a message inside a node is there (step 200).
  defp local_delivery(%{async_signals: :all}, _mailbox) do
    "a message to another process is on its way for any number of steps (async_signals: :all): the messages and signals of one sender to one receiver arrive in the order in which they were sent, those of different senders in any order; at once are a message of a process to itself, a gen_statem's own timeouts, the answer to an asynchronous cancel_timer, what a :pg scope tells its monitors, the answer of a start that failed, and the table that a process leaves to an heir if others cannot see the table"
  end

  defp local_delivery(scenario, mailbox) do
    "a message is in #{mailbox} when it is sent" <>
      if(scenario.async_signals,
        do:
          " (unless an earlier signal of its sender is still on its way to the receiver: then behind that)",
        else: ""
      ) <>
      ", so messages of different senders arrive in the order in which they were sent; the BEAM keeps an order for two processes only, and a message that arrives after a later one of another process (seen with off_heap queues) is covered with async_signals: :all only"
  end

  defp far_delivery(scenario) do
    names = Keyword.keys(scenario.nodes)

    links =
      case scenario.links do
        nil ->
          "every two of them linked at the start"

        [] ->
          "none of them linked at the start"

        links ->
          "linked at the start: " <> Enum.map_join(links, ", ", fn {a, b} -> "#{a} - #{b}" end)
      end

    global =
      cond do
        length(names) != 3 -> ""
        scenario.connect_all -> ", shared :global names with overlapping partition prevention"
        true -> ", local :global names (-connect_all false)"
      end

    "delivery: #{length(names)} nodes (#{Enum.join(names, ", ")}), #{links}" <>
      global <>
      if(scenario.auto_connect == false,
        do: ", a link is made only by Node.connect/1 (dist_auto_connect never)",
        else: ""
      ) <>
      "; on a node " <>
      local_delivery(scenario, "the mailbox") <>
      "; between two nodes a message is on its way for any number of steps, messages of one sender to one receiver arrive in the order they were sent, and one can be on its way when the link goes; a link goes or comes only where the scenario's code says so (Node.disconnect/1, Node.connect/1, a node that stops); a name of another node ({name, node}) is looked up by that node when the signal arrives (a message, a cast, a monitor; the monitor and the request of a call each when it arrives): the process that has the name then gets it, and with nobody a message is dropped and a monitor says noproc; such a signal keeps its place among all the messages and monitor requests of its sender to that node (the order of one connection); a monitor of a pid of another node is such a signal too: the process can end before the request arrives, and for one that has ended, then or before the monitor was asked for, noproc comes back; a link that goes or a node that stops before that makes it noconnection; the noproc of a monitor on its way back has no place among the messages of the processes of that node (one that took the name later, or one that answers a later message), where one connection has the noproc first; what another node is told of a death (the DOWN message of a monitor, the exit signal of a link) is on its way like a message: others can run before it arrives, and the DOWN message of a death that is on its way when the link goes or the node stops is lost and the watcher has noconnection, and so the exit signal of a link; the exit signal of Process.exit/2 to a process of another node is on its way too, in its place among the messages of its sender, and lost with the link between the nodes; a death does not wait for what is on its way between nodes: a message can arrive after its sender has ended, be lost with the link behind that death, or find another process under the name it was sent to, and what a process sent to a node arrives there before the news of its death; link/1 and unlink/1 of a process of another node are on their way too: each end has its own half of a link, so a process that has ended when the link arrives there gives noproc, a link between the nodes that goes first ends the half that is there with noconnection (the one that called link/1, or the one that has not heard of unlink/1 yet), and an exit signal that arrives after unlink/1 is dropped" <>
      if(scenario.async_signals != false,
        do: "",
        else:
          "; without async_signals the signals inside one node (link and unlink requests, a monitor request, an exit signal, a DOWN message) take effect when they are sent"
      ) <>
      "; nodes other than these, and a link that fails on its own, are not covered"
  end

  defp assumptions(scenario, compiled) do
    [
      delivery(scenario),
      "no crash injection: a process dies only by its own code, by an exit signal from another process of the scenario" <>
        if(scenario.nodes == [],
          do: "",
          else:
            ", or when a process of the scenario stops its node (GlaPlus.Node.stop/1: a halt, not a shutdown)"
        ),
      "bounds: integers #{scenario.bounds.min_int}..#{scenario.bounds.max_int}, mailbox length #{scenario.bounds.max_mailbox}, #{Map.get(scenario.bounds, :max_stack, 16)} return frames per process, #{Map.get(scenario.bounds, :max_spawns, 3)} processes started during the run; exceeding one is inconclusive",
      "properties observe, in the states between steps: the state of a server as of its last return, results of clients, which processes are alive or have ended and why, mailboxes, links, monitors, the processes started during the run and what the scenario's view functions read; not a callback that is half done"
    ] ++
      if(Scenario.node_steps?(scenario),
        do: [
          "node_steps: :together -- what a process does between two uses of a table of its node is one step where no other process of the node can run before it has gone on, and a step that only the process or its node can tell is taken before all others (a sleep begins before all others also beside a process of the node that can run; where no other process of the node can run, so do the taking of a message, the start of a receive, a send to another node over a link that is there, and Node.list/0); the states in between are not visited"
        ],
        else: []
      ) ++
      if(scenario.clock == :quiet,
        do: [
          "clock: :quiet -- code takes no time: the clock moves only when no process can take a step and every timer that is due has been delivered" <>
            if(temporal(scenario) == [],
              do: "",
              else:
                "; so beside processes that never rest no time passes, and what waits for its time does not happen in such a run (eventually:, leads_to:)"
            )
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
      end) ++
      remote_calls(scenario, compiled) ++
      lost_links(scenario, compiled) ++
      Scenario.ets_select_limits(scenario) ++
      Scenario.pg_order_assumptions(scenario) ++
      tables_of_the_dead(scenario, compiled) ++ compiled.assumptions
  end

  # (the first with three nodes and code that cuts a link or stops a node: of a
  # cut between two nodes nobody else can tell. The second with any code that
  # stops a node: the one that stopped it can)
  defp lost_links(scenario, compiled) do
    has? = fn ops -> Enum.any?(compiled.defs, &(&1 =~ ~r/OSys\("(#{ops})"/)) end

    if(length(scenario.nodes) == 3 and has?.("disconnect|node_stop"),
      do: [
        "a link that goes: the nodes at its ends notice it at the same moment, and so do all nodes linked to one that stops. On real nodes one can notice it later than the other, and until then list the other node and receive what that one had sent, also after it has heard of the cut through the third node; such a run is not explored"
      ],
      else: []
    ) ++
      if(scenario.nodes != [] and has?.("node_stop"),
        do: [
          "a node that stops: the link to it is gone when GlaPlus.Node.stop/1 returns. On real nodes the caller can still find the node in Node.list/0 then, and a send with :noconnect to it can still say :ok, until its {:nodedown, node} has come; such a run is not explored. Code that waits for {:nodedown, node} (:net_kernel.monitor_nodes/1, Node.monitor/2) before it goes on does the same in both"
        ],
        else: []
      )
  end

  defp tables_of_the_dead(scenario, compiled) do
    if scenario.async_signals != false and
         Enum.any?(
           compiled.assumptions,
           &String.starts_with?(&1, "ETS: tables may be used by any")
         ),
       do: [
         "async_signals with shared_ets: a process that ends gives up its tables, its name and its life at one moment for all others; the BEAM takes the tables first, and a run in which somebody sees that a table is gone while its owner still has its name is not explored"
       ],
       else: []
  end

  # (listed when the scenario has nodes and its code a call)
  defp remote_calls(scenario, compiled) do
    if scenario.nodes != [] and
         Enum.any?(compiled.assumptions, &String.starts_with?(&1, "GenServer.call timeouts")),
       do: [
         "GenServer.call, :gen_server.call and :gen_statem.call to a server on another node (a pid, {name, node}, a :global name) are three steps, as gen:call makes them: the request is on its way with a monitor of the server, the server handles it, the reply is on its way; a link that goes or a node that stops loses what is on its way and the caller exits with {{:nodedown, node}, _}, also when the server has handled the request; a server that is gone gives :noproc (between nodes when the answer of the server's node is back: a link that goes before that gives nodedown); a reply after nodedown or after a timeout is dropped; a name of another node is looked up when the monitor arrives and again when the request arrives (a server that takes the name between the two handles a request whose caller has :noproc; one that gives it up between the two leaves the caller waiting for its timeout). Not modelled: the links fail only where the scenario's code says"
       ],
       else: []
  end

  # ------------------------------------------------------------------
  # Trace rendering: one line per action, from the `last` variable.

  defp return_stack(vars, who, compiled, limit) do
    frame = Value.get(vars["frame"], who)

    position =
      case compiled.segment_labels[Value.get(frame, "pc")] do
        "continues after OSend at " <> site -> "after send at " <> site
        "continues after OCallT at " <> site -> "after call at " <> site
        other -> other
      end

    # A custom GLA_PRIV may still supply a kernel that only retained the
    # state before the step. Do not present that as the stack at overflow.
    keys = Value.get(vars["last"], "gla_stack")
    saved = keys || Enum.map(Value.get(Value.get(frame, "ctx"), "stk") || [], &Value.get(&1, "k"))

    frames =
      for key <- saved do
        case compiled.segment_labels[key] do
          "continues after the call of " <> site -> site
          "continues after " <> site -> site
          nil -> "internal return frame"
          site -> site
        end
      end

    %{limit: limit, position: position, frames: frames, at_overflow?: is_list(keys)}
  end

  defp format_stack(nil), do: ""

  defp format_stack(%{limit: limit, position: position, frames: frames, at_overflow?: exact}) do
    calls =
      frames
      |> Enum.chunk_by(& &1)
      |> Enum.map_join("", fn
        [site] -> "\n    #{site}"
        [site | _] = same -> "\n    #{site} (#{length(same)} frames)"
      end)

    label = if exact, do: "at overflow", else: "before the last step"

    "\n  Return stack #{label} (#{length(frames)} frames, limit #{limit}, innermost first)" <>
      calls <> if(position, do: "\n  Step began in #{position}", else: "")
  end

  defp render(states) do
    GlaPlus.Profile.phase(:trace)
    trace = lines(states)
    Process.put(:gla_rendered, {states, trace})
    GlaPlus.Profile.phase(:result)
    trace
  end

  defp lines(trace) do
    trace
    |> Enum.zip([nil | trace])
    |> Enum.flat_map(fn
      {%{n: n, vars: %{"last" => {:rec, %{"act" => act} = last}} = vars}, prev}
      when act != "init" ->
        p = Value.pid(last["p"])

        text =
          case {act, last["out"]} do
            # (the call that waited for a node to be down, or up, returns)
            {"gn_resume", ["sys", "node_" <> op, [node]]} ->
              ["GlaPlus.Node.#{op}(#{short(node)}) returns"]

            {"down", out} ->
              [describe_wait_over(out, last["p"], vars, prev)]

            _ ->
              [describe_in(act, last["in"]), describe_out(last["out"]), died(last, vars, prev)]
          end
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
  # (another kind of mailbox entry, such as a system request: as it is)
  defp message_term(m), do: {:rec, m}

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

  # A call or a start inside one node that ends without an answer. The
  # model has one name ("down") for the ways this can happen. An exit
  # reason does not tell them apart, a server can exit with :timeout too:
  # a call that times out is counted (sys.ctmo), one whose server died is
  # not.
  defp describe_wait_over(["start_timeout", started], _p, _vars, _prev),
    do: "the start times out, #{Value.pid(started)} is killed"

  defp describe_wait_over(["exit", reason], p, vars, prev) do
    why =
      if timeouts(vars) > timeouts(prev.vars), do: "the call times out", else: "callee is dead"

    # (a caller that catches the exit goes on)
    case Value.get(vars["status"], p) do
      {:rec, %{"alive" => false}} -> "#{why}, EXITS with #{short(reason)}"
      _ -> "#{why}, the call exits with #{short(reason, 120)}"
    end
  end

  defp timeouts(vars), do: Value.get(vars["sys"], "ctmo")

  # Terms in a trace line are cut to a readable length; the full values
  # are in the TLC output next to the model.
  defp short(value, max \\ 90) do
    text = Value.term(value)
    if String.length(text) > max, do: String.slice(text, 0, max) <> "…", else: text
  end

  defp describe_in("recv", {:rec, %{"k" => "call"} = m}),
    do: "handle_call(#{short(m["req"])}) from #{Value.pid(m["from"])}"

  defp describe_in("recv", {:rec, %{"k" => "oddcall"} = m}),
    do: "handle_call(#{short(m["req"])}) from #{short(m["from"], 40)}"

  defp describe_in("recv", {:rec, %{"k" => "cast"} = m}),
    do: "handle_cast(#{short(m["req"])})"

  defp describe_in("recv", {:rec, %{"k" => "info"} = m}),
    do: "handle_info(#{short(m["msg"])})"

  defp describe_in("recv", {:rec, %{"k" => "reply"} = m}),
    do: "handle_info(stray reply #{short(m["val"])})"

  defp describe_in("resume", {:rec, m}), do: "got reply #{short(m["val"])}"

  defp describe_in("fardown", _),
    do: "the monitor of its call says that the server or the link is gone"

  defp describe_in("fartimeout", _), do: "its call to another node times out:"
  defp describe_in("started", {:rec, m}), do: "the start returned #{short(m["val"])}"

  defp describe_in("event", {:rec, %{"type" => type, "content" => content}}),
    do: "event #{short(type, 40)}: #{short(content)}"

  defp describe_in("receive", {:rec, m}), do: "receive takes #{short(message_term(m))}"
  defp describe_in("timeout", _), do: "receive times out"
  defp describe_in("killed", _), do: "killed by an exit signal"
  defp describe_in("pg_sync", _), do: "the scope receives a peer membership update"

  defp describe_in("pg_ends", _),
    do:
      "the scope ends with badkey: a peer tells it of a leave from a group of which it has not told it yet"

  defp describe_in("pg_again", _),
    do:
      "the scope receives a second answer of a peer, with the members in the order of their pids"

  defp describe_in("gn_write", _), do: "the name server processes a registration change"
  defp describe_in("gn_down", _), do: "the name server removes a monitored registration"
  defp describe_in("gn_lost", _), do: "a name server handles a report of a lost connection"

  defp describe_in("gn_cut", _),
    do: "a name server handles a request to disconnect (overlapping partitions)"

  defp describe_in("gn_nodedown", _), do: "a name server handles a nodedown"

  defp describe_in("gn_reach", _),
    do: "a registration connects to a node its name server still lists"

  defp describe_in("gn_apply", [site, _late]),
    do:
      "the name server on #{short(site)} applies the exchanged names, which it had before the connection ended"

  defp describe_in("gn_apply", [site | _]),
    do: "the name server on #{short(site)} applies the exchanged names"

  defp describe_in("gn_insync", ["gn_ended", n, m]),
    do:
      "the name server on #{short(n)} hears that it is in sync with #{short(m)} and ends its session with it"

  defp describe_in("gn_insync", [_, n, m]),
    do: "a message to #{short(n)} that it is in sync with #{short(m)} changes nothing"

  defp describe_in("gn_stuck", [n, m]),
    do:
      "the name server on #{short(n)} locks, and waits for #{short(m)}, which has ended its session"

  defp describe_in("gn_erase", ["gn_erased", n, m]),
    do:
      "a late message from #{short(m)} makes the name server on #{short(n)} forget the names of its processes"

  defp describe_in("gn_erase", [_, n, m]),
    do: "a message of the ended session from #{short(m)} changes nothing on #{short(n)}"

  defp describe_in("gn_sync", ["unlock"]), do: "the name servers release their lock"
  defp describe_in("gn_sync", _), do: "the name servers exchange registrations"
  defp describe_in("erpc", site), do: "the erpc request reaches #{short(site)}"
  defp describe_in("gn_resolve", _), do: "the name server starts a conflict resolver"
  defp describe_in("gn_abort", _), do: "the name server cancels its resolver"
  defp describe_in("gn_resolved", _), do: "the name server applies the resolver's result"
  defp describe_in("gn_resume", _), do: "the :global request resumes"
  defp describe_in("gl_decide", site), do: "the lock server on #{short(site)} handles the request"
  defp describe_in("gl_arrive", site), do: "the lock reply from #{short(site)} arrives"
  defp describe_in("gl_down", _), do: "the lock server releases a disconnected holder"
  defp describe_in("connect", _), do: "the nodes reconnect"
  defp describe_in("bury", _), do: "is dead:"
  defp describe_in("fire", _), do: "timer:"
  defp describe_in("late", _), do: ""
  defp describe_in("reply", _), do: "next reply of the callback:"
  defp describe_in("stall", _), do: "nothing can run:"
  defp describe_in("tick", _), do: "time passes:"
  defp describe_in(_, _), do: ""

  defp describe_out(["ret", v]), do: "returns #{short(v)}"
  defp describe_out(["exit", r]), do: "EXITS with #{short(r)}"
  defp describe_out(["callexit", r]), do: "the call exits with #{short(r, 120)}"
  defp describe_out(["call", to, req]), do: "calls #{target(to)} with #{short(req)}"
  defp describe_out(["cast", to, req]), do: "casts #{short(req)} to #{target(to)}"
  defp describe_out(["send", to, msg]), do: "sends #{short(msg)} to #{target(to)}"
  defp describe_out(["reply", from, v]), do: "replies #{short(v)} to #{short(from)}"

  defp describe_out(["chose", v]), do: "chooses #{short(v)}"

  defp describe_out(["sys", "node_" <> op, [node]]), do: "GlaPlus.Node.#{op}(#{short(node)})"

  defp describe_out(["node_down", node, ended]),
    do:
      "has asked for it: the node #{short(node)} stops; its processes end (#{short(ended)}); its links, names and tables are gone"

  defp describe_out(["node_up", node, born]),
    do:
      "has asked for it: the node #{short(node)} starts again, with #{short(born)}; it has no link yet"

  defp describe_out(["sys", "gla_info_name", [pid | _]]),
    do: "process_info(#{short(pid, 40)}, :registered_name)"

  defp describe_out(["sys", "gla_info_links", [pid | _]]),
    do: "process_info(#{short(pid, 40)}, :links)"

  defp describe_out(["sys", op, args]),
    do: "#{op}(#{Enum.map_join(args, ", ", &short(&1, 40))})"

  defp describe_out(["spawn", who, how]) do
    "starts #{Value.pid(who)}" <>
      case Value.term(how) do
        ":link" -> ", linked"
        ":monitor" -> ", monitored"
        "{:tag, " <> _ -> ", monitored with a tag"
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

  # Exit from a link with a separate half at each end.
  defp describe_out(["signal", "farexit"]), do: "receives a link signal"

  # Local requests with async_signals, remote requests in both modes.
  defp describe_out(["signal", "linkreq"]), do: "is told of a link"
  defp describe_out(["signal", "unlinkreq"]), do: "is told that a link is taken away"

  defp describe_out(["signal", "linkreq_gone"]),
    do: "its link finds the process gone, noproc is on its way back"

  defp describe_out(["signal", kind]), do: "receives a #{kind} signal"

  # (async_signals: :all, a message between two processes of a node)
  defp describe_out(["gla_arrives", from, msg]),
    do: "a message from #{Value.pid(from)} arrives: #{short(msg)}"

  defp describe_out(["gla_dropped", from, msg]),
    do: "a message from #{Value.pid(from)} arrives and is dropped: #{short(msg)}"

  # (a signal to {name, node}: that node looks the name up when it arrives)
  defp describe_out(["named", "mail", to]),
    do: "has the name when a message to #{short(to)} arrives, and receives it"

  defp describe_out(["named", "monitor", to]),
    do: "has the name when a monitor of #{short(to)} arrives, and is monitored"

  defp describe_out(["named_nobody", "mail", to]),
    do: "its message to #{short(to)} arrives: nobody has the name, it is dropped"

  defp describe_out(["named_nobody", "monitor", to]),
    do: "its monitor of #{short(to)} arrives: nobody has the name, noproc is on its way back"

  # (a monitor of a pid of another node whose process is gone)
  defp describe_out(["named_gone", "monitor", to]),
    do:
      "its monitor of #{short(to)} arrives at that node: the process is gone, noproc is on its way back"

  defp describe_out(["signals", n]),
    do: "#{n} exit or monitor notification(s)"

  defp describe_out(["gla_tables", n]),
    do: "its #{n} table(s) go to their heirs or are deleted"

  defp describe_out(["timers", _n]), do: "the timer budget is used up and a timer is pending"

  defp describe_out(["calls", _n]),
    do: "the budget of call timeouts is used up and a call is waiting"

  defp describe_out(["timer", msg]), do: "receives #{short(msg)}"
  defp describe_out(["timer_cancelled", msg]), do: "#{short(msg)} cancelled in time"
  defp describe_out(["timer_sent", msg]), do: "has fired: #{short(msg)} is on its way"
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

  # NoProc is a TLA+ string. A process actually named noproc is a model
  # value and its name has no quotes.
  defp process_label(~s("noproc")), do: "no process"
  defp process_label(name), do: name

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
          "INCONCLUSIVE  #{r.reason}" <> format_stack(r.return_stack)

        :not_covered when r.exhaustive ->
          "NOT COVERED  #{r.reason}: not a pass"

        :not_covered ->
          "NOT COVERED  #{r.reason}: not a pass (not exhaustive)"

        :no_violation_found ->
          {:random, opts} = r.search

          "NO VIOLATION FOUND in #{opts[:runs]} random runs of depth ≤ #{opts[:depth]} (seed #{opts[:seed]}): not a pass" <>
            Enum.map_join(r.limits, "", &("\n  " <> &1))
      end

    head =
      case r.search do
        {:random, opts} when r.kind != :no_violation_found ->
          search =
            "a random search (TLC simulation mode, #{opts[:runs]} runs of depth ≤ #{opts[:depth]}, seed #{opts[:seed]})"

          head <>
            if(r.kind == :counterexample,
              do: "\n  found by #{search}: the trace is a run of the model like any other",
              else: "\n  in #{search}"
            )

        _ ->
          head
      end

    head =
      if Enum.any?(r.assumptions, &String.starts_with?(&1, "floats are exact fractions")),
        do:
          head <>
            "\n  with floats as exact fractions (floats: :fractions): not what the BEAM computes where a double is rounded",
        else: head

    head = head <> Enum.map_join(stub_lines(r.assumptions), "", &("\n  " <> &1))

    head = if r.stats[:cache_hit], do: head <> "\n  cache hit (reused TLC output)", else: head

    width = r.trace |> Enum.map(&String.length(process_label(&1.proc))) |> Enum.max(fn -> 0 end)

    steps =
      Enum.map(r.trace, fn s ->
        "  #{String.pad_leading(to_string(s.n - 1), 3)} [#{String.pad_trailing(process_label(s.proc), width)}] #{s.text}" <>
          if(s.loc in [nil, ""], do: "", else: "    (#{s.loc})")
      end)

    # (the steps are counted from 0 here, the start)
    last = if r.trace == [], do: 0, else: List.last(r.trace).n - 1

    steps =
      if r.loop,
        do:
          steps ++
            [
              if(r.loop - 1 == last,
                do: "  and from here the run repeats step #{last} for ever",
                else:
                  "  and from here the run goes back to step #{r.loop - 1}: it repeats the steps #{r.loop - 1} to #{last} for ever"
              )
            ],
        else: steps

    tail =
      [
        r.cover != [] &&
          "cover: " <> Enum.map_join(r.cover, "; ", &cover_line(&1, r)),
        r.terminals &&
          "terminal observations: " <>
            Enum.map_join(
              Enum.sort(r.terminals),
              ", ",
              if(r.elixir_terminals, do: &inspect/1, else: &Value.plain/1)
            ),
        r.terminals && r.kind != :pass && r.limits != [] &&
          "terminal observations are not exhaustive: " <> Enum.join(r.limits, "; "),
        r.terminals_reason &&
          "terminal observations: NOT KNOWN (#{r.terminals_reason})",
        r.stats[:distinct] &&
          "states: #{r.stats[:generated]} generated, #{r.stats[:distinct]} distinct" <>
            if(r.stats[:depth], do: ", depth #{r.stats[:depth]}", else: ""),
        r.search != :exhaustive && r.stats[:checked] &&
          "states: #{r.stats[:checked]} checked in the random runs (not distinct states)",
        r.stats[:tlc_ms] &&
          "time: translation #{secs(r.stats[:translate_ms])}, TLC #{secs(r.stats[:tlc_ms])}#{runs_text(r.stats[:tlc_runs])} (generated module #{div(r.stats[:code_bytes], 1024)} KB)",
        r.dir && "model: #{Path.relative_to_cwd(r.dir)}"
      ]
      |> Enum.filter(& &1)

    Enum.join([head] ++ steps ++ tail, "\n")
  end

  # One line for each stub that the check did not use, from the assumptions
  # that name it (GlaPlus.Compiler).
  defp stub_lines(assumptions) do
    inside =
      for text <- assumptions,
          [_, mfa, where] <- [Regex.run(~r/^the stub of (.+?) is not used inside (.+?): /, text)],
          reduce: %{} do
        acc -> Map.update(acc, mfa, [where], &(&1 ++ [where]))
      end

    nowhere =
      for "stubs that replace nothing" <> text <- assumptions,
          [_, list] = String.split(text, "calls the function: ", parts: 2),
          mfa <- String.split(list, ~r/(?<=\d), /),
          do: mfa

    Enum.map(Enum.sort(inside), fn {mfa, wheres} ->
      also = if mfa in nowhere, do: ", and nothing else calls it", else: ""
      "the stub of #{mfa} is not used inside #{Enum.join(wheres, ", ")}#{also}"
    end) ++
      for mfa <- nowhere, not is_map_key(inside, mfa) do
        "the stub of #{mfa} replaces nothing: no translated code calls it"
      end
  end

  defp cover_line(c, r) do
    where = if c.at == :end, do: " (at an end)", else: ""

    status =
      case c.status do
        :reached ->
          "reached"

        :not_reached ->
          "NOT REACHED in any run"

        :not_reached_within_bounds ->
          "NOT REACHED within the bounds"

        :not_known when r.search != :exhaustive and r.kind == :no_violation_found ->
          "not reached in these random runs (says nothing)"

        :not_known ->
          "not known (the search stopped before it was done)"
      end

    "#{c.name}#{where} #{status}"
  end

  # more than one run of TLC: what each was for
  defp runs_text(runs) when is_list(runs) and length(runs) > 1 do
    names = %{
      "MC" => "properties",
      "probe" => "is there a successful run",
      "outcomes" => "all outcomes",
      "live" => "the same with fewer states"
    }

    names =
      Map.new(runs, fn {c, _ms} ->
        {c,
         names[c] ||
           cond do
             c =~ ~r/^eventually_/ -> "which eventually:"
             c =~ ~r/^leads_to_/ -> "which leads_to:"
             c =~ ~r/^along_/ -> "its trace"
             c == "trace" -> "which step"
             true -> nil
           end}
      end)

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
      limits: result.limits,
      cover:
        Enum.map(result.cover, fn c ->
          %{name: to_string(c.name), at: Atom.to_string(c.at), status: Atom.to_string(c.status)}
        end),
      search:
        case result.search do
          {:random, opts} -> Map.new(opts, fn {k, v} -> {Atom.to_string(k), v} end)
          other -> Atom.to_string(other)
        end,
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
