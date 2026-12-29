defmodule GlaPlus.FairSteps do
  @moduledoc """
  Compares what the kernel says can happen with the steps that `Next` has.

  Fairness is written with predicates of a state (`GlaCanRun`, `GlaCanPg`, and
  `ENABLED` of the kernel's own actions, which have no generated code in them).
  If one is true where there is no such step, a run that is stuck counts as unfair
  and a wrong program can pass; if one is false where there is a step, a run that
  leaves a process waiting counts as fair and a right program can fail.

  `compare/2` asks nothing of TLC about generated code but the steps themselves,
  so it ends where a comparison with `ENABLED` of a process's step does not
  (`GlaPlus.CanRun`). TLC takes the parts of a next-state relation in their order:
  the first notes what the predicates say of the state, the second is the
  model's own and notes the condition of each step, the third compares. In
  every state:

    * a condition of `GlaFair` can be met, as the kernel says, if and only if one
      of the steps meets it (the actions themselves decide which, on the
      step that is there);
    * a process whose next step is said to be a cut has a step that is one;
    * `GlaStepOf` of priv/tla/GlaLive.inc, which reads `last`, says of each step
      the conditions that the actions say.

  A state in which `:pg` has more on its way than the bound allows is left out:
  its only step stops the check.
  """
  alias GlaPlus.{Check, Scenario, TLC}
  alias GlaPlus.TLC.Output

  @kinds [
    {"Bury", "bury"},
    {"Late", "late"},
    {"Timer", "timer"},
    {"Tick", "tick"},
    {"PgForget", "pgforget"},
    {"RgForget", "rgforget"},
    {"Unlock", "unlock"},
    {"Connect", "connect"},
    {"Partition", "partition"},
    {"Reach", "reach"},
    {"Exchange", "exchange"},
    {"Resolved", "resolved"},
    {"NameDown", "namedown"}
  ]

  @doc "The names of the conditions, as `GlaStepOf` has them."
  def kinds, do: Enum.sort(~w(run signal lock name pg) ++ Enum.map(@kinds, &elem(&1, 1)))

  @doc """
  `{:ok, info}`, `{:differs, text}` with TLC's trace, `{:timeout, info}` or `{:error,
  text}`. `info` has the number of `states` and what was `seen`: the kinds of
  condition with the `act` and the first word of `out` of a step that met them
  (`"none"`: a step that is not certain).

  Options: `limit:` in seconds; `view: true` for one state of each view, with the
  `last` that TLC came to first (`GlaCanRun` reads it only to tell a step that
  leads back to its own state); `random: [runs:, depth:, seed:]`, runs of TLC's
  simulation mode in place of every state, for a program with too many (the
  steps of each state on the way are all worked out); `kernel:` and `live:`, functions of the text of
  GlaKernel.tla and GlaLive.inc that return the one to compare.
  """
  def compare(scenario, opts \\ []) do
    scenario = %{
      Scenario.new(scenario)
      | search: :exhaustive,
        node_steps: :apart,
        workers: 1
    }

    dir = Check.prepare!(scenario)
    kernel = Path.join(dir, "GlaKernel.tla")
    File.write!(kernel, Keyword.get(opts, :kernel, & &1).(File.read!(kernel)))

    live = File.read!(Path.join(:code.priv_dir(:gla_plus), "tla/GlaLive.inc"))
    [_, rest] = String.split(live, "\nGlaStepOf(gla_any) ==\n")
    [step_of, _] = String.split(rest, "\nGlaConditions ==\n")
    step_of = Keyword.get(opts, :live, & &1).("GlaStepOf(gla_any) ==\n" <> step_of)

    [constants, rest] = dir |> Path.join("MC.cfg") |> File.read!() |> String.split("INIT ")
    [init, "NEXT " <> next | _] = String.split(rest, "\n")

    File.write!(Path.join(dir, "GlaFairSteps.tla"), module(step_of, init, next))

    File.write!(Path.join(dir, "fair_steps.cfg"), """
    #{constants}
    INIT GlaFsInit
    NEXT GlaFsNext
    #{if opts[:view], do: "VIEW view"}
    CHECK_DEADLOCK FALSE
    #{if opts[:random], do: "INVARIANT GlaFsNormal"}
    """)

    limit = Keyword.get(opts, :limit, 60)

    {how, raw} =
      TLC.run(dir,
        config: "fair_steps.cfg",
        module: "GlaFairSteps.tla",
        timeout: limit,
        simulate: opts[:random]
      )

    out = Output.parse(raw)
    info = %{states: states(out.stats, raw), seen: seen(raw)}

    cond do
      raw =~ "GLA_DIFFERS" -> {:differs, raw}
      out.outcome == :no_error -> {:ok, info}
      how == :timeout -> {:timeout, info}
      true -> {:error, raw}
    end
  end

  # (of a search that was stopped: what TLC said last)
  defp states(%{checked: n}, _raw), do: n
  defp states(%{distinct: n}, _raw) when n > 0, do: n

  defp states(_stats, raw) do
    case Regex.scan(~r/([\d,]+) distinct states found/, raw) do
      [] ->
        0

      found ->
        found |> List.last() |> Enum.at(1) |> String.replace(",", "") |> String.to_integer()
    end
  end

  defp seen(raw) do
    for [_, kind, act, out] <- Regex.scan(~r/<<"GLA_SEEN", "(\w+)", "(\w+)", "?([^">]*)"?>>/, raw),
        uniq: true,
        do: {kind, act, out}
  end

  defp module(step_of, init, next) do
    sets = fn text -> Enum.map_join(@kinds, " \\cup ", text) end

    """
    ---------------------------- MODULE GlaFairSteps ----------------------------
    EXTENDS MC
    #{step_of}
    GlaIsStepOf(gla_any) ==
      {<<"run", p, NoProc>> : p \\in {p \\in Procs : last'.p = p /\\ ~GlaCutNext(p) /\\ GlaFairRun(p)}}
      \\cup {<<"signal", x[1], x[2]>> : x \\in {x \\in Procs \\X Procs : GlaFairSignal(x[1], x[2])}}
      \\cup {<<"lock", p, NoProc>> : p \\in {p \\in Procs : GlaFairLock(p)}}
      \\cup {<<"name", p, NoProc>> : p \\in {p \\in Procs : GlaFairName(p)}}
      \\cup {<<"pg", p, NoProc>> : p \\in {p \\in Procs : GlaFairPg(p)}}
      \\cup #{sets.(fn {name, k} -> "(IF GlaFair#{name}(0) THEN {<<\"#{k}\", NoProc, NoProc>>} ELSE {})" end)}
    GlaCanAll(gla_any) ==
      {<<"run", p, NoProc>> : p \\in {p \\in Procs : GlaCanRun(p)}}
      \\cup {<<"signal", x[1], x[2]>> : x \\in {x \\in Procs \\X Procs : ENABLED <<GlaFairSignal(x[1], x[2])>>_GlaFairVars}}
      \\cup {<<"lock", p, NoProc>> : p \\in {p \\in Procs : GlaCanDo(GlaFairLock, p)}}
      \\cup {<<"name", p, NoProc>> : p \\in {p \\in Procs : GlaCanDo(GlaFairName, p)}}
      \\cup {<<"pg", p, NoProc>> : p \\in {p \\in Procs : GlaCanPg(p)}}
      \\cup #{sets.(fn {name, k} -> "(IF GlaCanDo(GlaFair#{name}, 0) THEN {<<\"#{k}\", NoProc, NoProc>>} ELSE {})" end)}
    GlaFsCuts == {p \\in Procs : halt = <<>> /\\ Alive(p) /\\ Calm /\\ GlaCutNext(p)}
    GlaFsFull == \\E q \\in DOMAIN pgNet : \\E n \\in DOMAIN pgNet[q].pending : Len(pgNet[q].pending[n]) > MaxMailbox
    GlaFsHere == <<GlaFairVars, pgNet, lifecycle, gla_turn, gla_doze, gla_far>>

    \\* (IF, and a value: in a step TLC takes every part of a disjunction)
    \\* 7: the state, what can be done, whose next step is a cut; what was done, who
    \\* cut. 8: what has been printed.
    GlaFsInit == #{init} /\\ TLCSet(7, <<>>) /\\ TLCSet(8, {})
    GlaFsBegin == TLCSet(7, [at |-> GlaFsHere, can |-> GlaCanAll(0), cuts |-> GlaFsCuts, did |-> {}, cut |-> {}])
    GlaFsSay(gla_what) ==
      (\\A x \\in gla_what : x \\in TLCGet(8) \\/ (PrintT(<<"GLA_SEEN", x[1], x[2], x[3]>>) /\\ TLCSet(8, TLCGet(8) \\cup {x}))) = TRUE
    GlaFsNote ==
      \\E gla_is \\in {GlaIsStepOf(0)} : \\E gla_says \\in {GlaStepOf(0)} :
        /\\ Assert(TLCGet(7).at = GlaFsHere, "GLA_NOTE is of another state")
        /\\ IF halt # <<>> \\/ GlaFsFull \\/ GlaFsHere' = GlaFsHere \\/ gla_is = gla_says THEN TRUE
           ELSE Assert(FALSE, <<"GLA_DIFFERS", "step", last', "is", gla_is, "but GlaStepOf", gla_says>>)
        /\\ IF halt # <<>> \\/ GlaFsHere' = GlaFsHere THEN TRUE
           ELSE /\\ \\E gla_out \\in {IF Len(last'.out) > 0 /\\ last'.act \\notin {"run", "event", "resume", "recv", "receive", "reply"} THEN last'.out[1] ELSE ""} :
                     GlaFsSay({<<x[1], last'.act, gla_out>> : x \\in IF gla_is = {} THEN {<<"none">>} ELSE gla_is})
                /\\ TLCSet(7, [TLCGet(7) EXCEPT
                       !.did = @ \\cup gla_is,
                       !.cut = @ \\cup {p \\in Procs : last'.p = p /\\ (sys'.conn # sys.conn \\/ halt' # <<>>) /\\ GlaFairRun(p)}])
    GlaFsEnd ==
      \\E g \\in {TLCGet(7)} :
        /\\ Assert(g.at = GlaFsHere, "GLA_NOTE is of another state")
        /\\ IF halt # <<>> \\/ GlaFsFull \\/ (g.can = g.did /\\ g.cuts \\subseteq g.cut) THEN TRUE
           ELSE Assert(FALSE, <<"GLA_DIFFERS", "state", "can without a step", g.can \\ g.did, "a step that cannot be", g.did \\ g.can,
                             "no cut", g.cuts \\ g.cut>>)
    \\* (an IF: one action also for the simulation, which else works out one part)
    GlaFsNext ==
      IF halt = <<>> \\/ halt # <<>>
      THEN \\/ GlaFsBegin /\\ FALSE /\\ UNCHANGED vars
           \\/ #{next} /\\ GlaFsNote
           \\/ GlaFsEnd /\\ FALSE /\\ UNCHANGED vars
      ELSE FALSE
    GlaFsNormal == <<view, last>> = <<view, last>>
    =============================================================================
    """
  end
end

defmodule GlaPlus.FairSteps.Recorder do
  @moduledoc """
  An ExUnit formatter that adds the scenarios of a test run to the file
  GLA_SCENARIOS, those of `GlaPlus.Check.run/2`, `run_many/1` and `prepare!/1`: `{key,
  scenario}`, one for each model (scripts/fair_steps.exs).
  """
  use GenServer
  alias GlaPlus.{Check, Scenario}

  @impl true
  def init(_opts) do
    tracer = spawn_link(fn -> collect(%{}) end)
    Code.ensure_loaded!(Check)
    :erlang.trace(:all, true, [:call, {:tracer, tracer}])
    1 = :erlang.trace_pattern({Check, :run, 2}, true, [:local])
    1 = :erlang.trace_pattern({Check, :run_many, 1}, true, [:local])
    1 = :erlang.trace_pattern({Check, :prepare!, 1}, true, [:local])
    {:ok, tracer}
  end

  @impl true
  def handle_cast({:suite_finished, _}, tracer) do
    :erlang.trace(:all, false, [:call])
    delivered = :erlang.trace_delivered(:all)
    receive do: ({:trace_delivered, :all, ^delivered} -> :ok)
    send(tracer, {:done, self()})
    path = System.fetch_env!("GLA_SCENARIOS")

    was =
      if File.exists?(path), do: path |> File.read!() |> :erlang.binary_to_term(), else: []

    receive do
      {:scenarios, new} ->
        all = Enum.uniq_by(was ++ new, &elem(&1, 0))
        File.write!(path, :erlang.term_to_binary(all))
    end

    {:noreply, tracer}
  end

  def handle_cast(_event, tracer), do: {:noreply, tracer}

  defp collect(seen) do
    receive do
      {:trace, _, :call, {Check, :run_many, [scenarios]}} ->
        collect(Enum.reduce(scenarios, seen, &add(&2, &1)))

      {:trace, _, :call, {Check, _, [scenario | _]}} ->
        collect(add(seen, scenario))

      {:done, to} ->
        send(to, {:scenarios, for({key, {_, s}} <- seen, do: {key, s})})
    end
  end

  # What does not change the steps of the model is left out: the laws, how it is
  # searched. (A law in Elixir can bring modules, so files: stays.)
  @no_steps %{
    search: :exhaustive,
    node_steps: :apart,
    workers: 1,
    invariants: [],
    properties: [],
    props: nil,
    finally: [],
    cover: [],
    cover_finally: [],
    eventually: [],
    leads_to: [],
    checks: [],
    refines: [],
    observe: false,
    replay: [],
    skip_generic: []
  }

  defp add(seen, scenario) do
    # (gla_owed is a variable of the model: Laws.answered/1 stays)
    owed = Map.get(scenario, :leads_to, [])
    s = scenario |> Scenario.new() |> struct!(@no_steps)
    s = if inspect(owed) =~ "call_answered", do: %{s | leads_to: owed}, else: s
    key = Map.drop(s, [:name, :timeout, :translate_timeout, :allow_crash, :expect_exit])
    Map.put_new(seen, :erlang.phash2(key, 4_294_967_296), {map_size(seen), s})
  rescue
    # (a scenario that the test expects to be refused)
    _ -> seen
  end
end
