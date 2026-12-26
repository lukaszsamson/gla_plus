defmodule GlaPlus.CanRun do
  @moduledoc """
  Compares the kernel's own account of what can happen with TLC's.

  `GlaFair` (GlaKernel.tla) does not ask TLC for `ENABLED` of a process's
  step, which can take for ever: `GlaCanRun(p)` and `GlaCanPg(q)` state the
  guards of the actions once more. If one of them were true where the action
  cannot be taken, a run that is stuck would count as unfair and a wrong
  program could pass `eventually:` or `leads_to:`.

  `compare/4` checks in every state of a scenario, for each process:

    * `GlaCanRun(p)` is `ENABLED` of `GlaFairRun(p)`, but for a process whose
      next step is a cut (`GlaCutNext`), of which `GlaCanRun` says no on
      purpose;
    * a process of which `GlaCutNext` says that can take a step that ends a
      connection, or one that stops the check (a cut that is not modelled);
    * `GlaCanPg(q)` is `ENABLED` of `GlaFairPg(q)`.

  There are two ways to do it. `:enabled` has these as invariants. TLC works out
  `ENABLED` without keeping the values of `LET`, and does not get to an end
  where a step has much code. `:steps` asks the same without `ENABLED`:
  beside the program's own steps there is one from each state to a copy of it
  that notes a process and what the kernel says of it. The copy's only step is
  that process's. If the kernel says yes and there is none, TLC reports a
  deadlock; if it says no and there is one, it leads to a state that is wrong.
  """
  alias GlaPlus.{Check, TLC}
  alias GlaPlus.TLC.Output

  @common ~S"""
  GlaCuts1(p) == halt = <<>> /\ Alive(p) /\ Calm /\ GlaCutNext(p)
  GlaCutStep(p) == sys'.conn # sys.conn \/ halt' # <<>>
  """

  @enabled @common <>
             ~S"""
             GlaSameRun == \A p \in Procs : GlaCanRun(p) = (ENABLED <<GlaFairRun(p)>>_GlaFairVars /\ ~GlaCuts1(p))
             GlaSameCut == \A p \in Procs : GlaCuts1(p) => ENABLED (GlaFairRun(p) /\ GlaCutStep(p))
             GlaSamePg == \A q \in Procs : GlaCanPg(q) = ENABLED <<GlaFairPg(q)>>_<<GlaFairVars, pgNet>>
             """

  # gla_probe: <<>> in the states of the program, <<what, process, answer>> in a
  # copy, <<"done">> or <<"wrong">> after it (all that are done are one state)
  @steps @common <>
           ~S"""
           VARIABLE gla_probe
           GlaAll == <<vars, gla_turn, gla_doze, gla_far>>
           GlaProbeInit == Init /\ gla_probe = <<>>
           GlaProbeStep ==
             \/ /\ gla_probe[1] = "run"
                /\ GlaFairRun(gla_probe[2]) /\ GlaFairVars' # GlaFairVars
                /\ gla_probe[3] = "cut" => GlaCutStep(gla_probe[2])
                /\ UNCHANGED <<pgNet, lifecycle, gla_turn, gla_doze, gla_far>>
             \/ gla_probe[1] = "pg" /\ GlaFairPg(gla_probe[2])
           GlaProbeNext ==
             \/ gla_probe = <<>> /\ Next /\ gla_probe' = <<>>
             \/ /\ gla_probe = <<>> /\ UNCHANGED GlaAll
                /\ \E p \in Procs :
                     \/ gla_probe' = <<"run", p, IF GlaCuts1(p) THEN "cut" ELSE IF GlaCanRun(p) THEN "yes" ELSE "no">>
                     \/ pgNet # <<>> /\ gla_probe' = <<"pg", p, IF GlaCanPg(p) THEN "yes" ELSE "no">>
             \/ Len(gla_probe) = 3 /\ GlaProbeStep /\ gla_probe' = IF gla_probe[3] = "no" THEN <<"wrong">> ELSE <<"done">>
             \/ Len(gla_probe) = 3 /\ gla_probe[3] = "no" /\ gla_probe' = <<"done">> /\ UNCHANGED GlaAll
             \/ Len(gla_probe) = 1 /\ UNCHANGED <<GlaAll, gla_probe>>
           GlaProbeView == IF gla_probe = <<"done">> THEN <<>> ELSE <<GlaAll, gla_probe>>
           GlaProbeOk == gla_probe # <<"wrong">>
           """

  # (`last` is in the states, as in a check of `eventually:`)
  @enabled_cfg """
  INIT Init
  NEXT Next
  CHECK_DEADLOCK FALSE
  INVARIANTS
    GlaSameRun
    GlaSameCut
    GlaSamePg
  """

  @steps_cfg """
  INIT GlaProbeInit
  NEXT GlaProbeNext
  VIEW GlaProbeView
  CHECK_DEADLOCK TRUE
  INVARIANTS
    GlaProbeOk
  """

  @doc """
  `{:ok, states}`, `{:differs, text}` with TLC's trace, `:timeout` if TLC did not
  get to the end in `limit` seconds, or `{:error, text}`.

  Whatever the scenario asks for is checked first, which makes the model; its
  result does not matter. `change` is given the text of the kernel and returns
  the one that is compared.
  """
  def compare(scenario, how, limit \\ 60, change \\ & &1) do
    %{dir: dir} = result = Check.run(scenario)
    if dir == nil, do: raise("no model: " <> Check.format(result))

    {defs, cfg} =
      case how do
        :enabled -> {@enabled, @enabled_cfg}
        :steps -> {@steps, @steps_cfg}
      end

    mc = Path.join(dir, "MC.tla")
    [head, rest] = mc |> File.read!() |> String.split("\nGlaMinInt == ")
    File.write!(mc, head <> "\n" <> defs <> "GlaMinInt == " <> rest)

    kernel = Path.join(dir, "GlaKernel.tla")
    File.write!(kernel, change.(File.read!(kernel)))

    [constants, _] = dir |> Path.join("MC.cfg") |> File.read!() |> String.split("INIT ")
    File.write!(Path.join(dir, "can.cfg"), constants <> cfg)

    {_, raw} = TLC.run(dir, config: "can.cfg", timeout: limit)

    case Output.parse(raw) do
      %{outcome: :no_error, stats: stats} -> {:ok, stats.distinct}
      %{outcome: {:invariant, _}} -> {:differs, raw}
      %{outcome: :deadlock} -> {:differs, raw}
      %{outcome: other} -> if(raw =~ "Finished in", do: {:error, inspect(other)}, else: :timeout)
    end
  end
end
