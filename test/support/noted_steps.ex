defmodule GlaPlus.NotedSteps do
  @moduledoc """
  Compares the two accounts of what is certain to happen (step 201).

  The small check of `eventually:` asks the kernel (`GlaFair`: the actions
  themselves, `GlaCanRun` and `ENABLED`). The one of many states notes the steps
  that TLC finds (priv/tla/GlaLive.inc). `compare/2` checks both ways, over the
  whole model of a scenario, with `last` in the states:

    * each step: the conditions that `GlaStepOf` says it is one of are those
      whose action it is;
    * each state: a condition has a step in the note if and only if the kernel
      says that it can be taken.
  """
  alias GlaPlus.{Check, TLC}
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

  @doc """
  `{:ok, states}`, `{:differs, text}`, `:timeout` or `{:error, text}`. `change` is
  given the text of GlaLive.tla and returns the one that is compared.
  """
  def compare(scenario, limit \\ 60, change \\ & &1) do
    scenario =
      if scenario[:eventually] || scenario[:leads_to],
        do: scenario,
        else:
          Map.merge(scenario, %{
            files: Enum.uniq(["test/fixtures/eventually.ex" | scenario.files]),
            eventually: [{Fix.Eventually, :always}]
          })

    %{dir: dir} = result = Check.run(scenario)
    if dir == nil, do: raise("no model: " <> Check.format(result))
    live = Path.join(dir, "GlaLive.tla")
    File.write!(live, change.(File.read!(live)))

    kinds =
      Enum.map_join(@kinds, " \\cup ", fn {name, k} ->
        "(IF GlaFair#{name}(0) THEN {<<\"#{k}\", NoProc, NoProc>>} ELSE {})"
      end)

    can =
      Enum.map_join(@kinds, " \\cup ", fn {name, k} ->
        "(IF GlaCanDo(GlaFair#{name}, 0) THEN {<<\"#{k}\", NoProc, NoProc>>} ELSE {})"
      end)

    # (the kernel says no of a process with one step that leads to where it is,
    # if that was the last step too)
    File.write!(Path.join(dir, "GlaSame.tla"), """
    ------------------------------ MODULE GlaSame ------------------------------
    EXTENDS GlaLive
    GlaIsStepOf(gla_any) ==
      {<<"run", p, NoProc>> : p \\in {p \\in Procs : last'.p = p /\\ ~GlaCutNext(p) /\\ GlaFairRun(p)}}
      \\cup {<<"signal", x[1], x[2]>> : x \\in {x \\in Procs \\X Procs : GlaFairSignal(x[1], x[2])}}
      \\cup {<<"lock", p, NoProc>> : p \\in {p \\in Procs : GlaFairLock(p)}}
      \\cup {<<"name", p, NoProc>> : p \\in {p \\in Procs : GlaFairName(p)}}
      \\cup {<<"pg", p, NoProc>> : p \\in {p \\in Procs : GlaFairPg(p)}}
      \\cup #{kinds}
    GlaCanAll(gla_any) ==
      {<<"run", p, NoProc>> : p \\in {p \\in Procs : GlaCanRun(p)}}
      \\cup {<<"signal", x[1], x[2]>> : x \\in {x \\in Procs \\X Procs : ENABLED <<GlaFairSignal(x[1], x[2])>>_GlaFairVars}}
      \\cup {<<"lock", p, NoProc>> : p \\in {p \\in Procs : GlaCanDo(GlaFairLock, p)}}
      \\cup {<<"name", p, NoProc>> : p \\in {p \\in Procs : GlaCanDo(GlaFairName, p)}}
      \\cup {<<"pg", p, NoProc>> : p \\in {p \\in Procs : GlaCanPg(p)}}
      \\cup #{can}
    GlaSameStep ==
      \\/ halt' # <<>> \\/ halt # <<>> \\/ (vars' = vars) \\/ GlaStepOf(0) = GlaIsStepOf(0)
      \\/ (PrintT(<<"GLA_DIFFERS", "step", last', GlaStepOf(0), GlaIsStepOf(0)>>))
    GlaSameState ==
      \\/ halt # <<>>
      \\/ LET g == TLCGet(5)
             gla_can == GlaCanAll(0)
             noted == IF g.at = GlaHere THEN g.away \\cup g.loops ELSE {}
             gla_idle == IF g.at = GlaHere /\\ last \\in g.said THEN g.loops \\ g.away ELSE {}
         IN gla_can \\subseteq noted /\\ noted \\ gla_idle \\subseteq gla_can
      \\/ ~PrintT(<<"GLA_DIFFERS", "state", GlaCanAll(0), TLCGet(5).away, TLCGet(5).loops, last>>)
    GlaSameAlways == <>[]GlaSameState
    \\* (all but gla_no, the number of a state, which would make every one new)
    GlaSameView == <<GlaHere, sys, last>>
    =============================================================================
    """)

    [constants, _] = dir |> Path.join("MC.cfg") |> File.read!() |> String.split("INIT ")

    File.write!(
      Path.join(dir, "same.cfg"),
      constants <>
        """
        INIT GlaLiveInit
        NEXT GlaLiveNext
        VIEW GlaSameView
        CHECK_DEADLOCK FALSE
        ACTION_CONSTRAINT GlaSameStep
        PROPERTIES
          GlaSameAlways
        """
    )

    {_, raw} = TLC.run(dir, config: "same.cfg", module: "GlaSame.tla", timeout: limit)
    out = Output.parse(raw)

    cond do
      raw =~ "GLA_DIFFERS" -> {:differs, raw}
      out.outcome == :no_error -> {:ok, out.stats.distinct}
      raw =~ "Finished in" -> {:error, inspect(out.outcome)}
      true -> :timeout
    end
  end
end
