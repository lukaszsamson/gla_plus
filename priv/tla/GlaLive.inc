\* ===========================================================================
\* GlaLive: `eventually:` and `leads_to:` of a program with many states (step
\* 201). Pasted into GlaLive.tla, which extends MC and is read only by the
\* checks of its own configs. It comes after
\*   VARIABLE gla_open   for each entry: what it asks for is still to come
\*   GlaOpenNext         gla_open with what the predicates say of this state
\*   GlaCallsSeen        what a predicate reads of `last` (GlaCallOf) and of
\*                       gla_owed (GlaOwed.inc), or <<>>
\*   GlaLiveStep         Next, or GlaOwedStep
\*
\* The small check (GlaFair in GlaKernel.tla) has `last` in its states and asks
\* at each step what could have been done instead. Here the states are those of
\* a check of states, by the VIEW, and what was possible is noted while TLC
\* works it out anyway.
\*
\* Why a VIEW alone is wrong (step 192). TLC keeps one step from a state to a
\* state. If p and q both lead from s to t it keeps p's, with p's `last`. Asked
\* of that step alone, q did nothing, though it could: q seems to starve, no
\* run is fair, everything holds. The steps are lost, and nothing else: which
\* steps there are from s depends on the view of s only. So all of them are
\* noted in TLC's register 5 as Next gives them (GlaNote), before TLC drops
\* any, and fairness asks the note. TLC works out all the steps of a state,
\* then asks the formula of that state and of its steps, and then goes on to
\* the next state; with a formula that needs no tableau that is all it does.
\* (With a tableau it comes back to states it has done. So the formulas here
\* are []<> and <>[] of states and steps only, and gla_open has the history.)
\* GlaKnown stops the check if the note is not of the state in question.
\*
\* What is fair is what GlaFair says of the states with `last`, said of the
\* views. Let i be a condition of GlaFair, s a view, and a loop a step from s
\* to s: with `last` it is a change, if `last` was another.
\*   - A run that leaves its view for ever again. Condition i is met infinitely
\*     often if one of its steps is taken (from s to t, also where TLC has kept
\*     another one's), if there is no such step from s, or if there is a loop
\*     of i at s: the run can take it when it is there, and no predicate sees
\*     that. (Not a change with `last`: then the step to s was one of i.)
\*   - A run that stays in s. Nothing certain leads away from s and there is at
\*     most one loop: it comes to rest with `last` too. Or there are two loops
\*     that differ in `last`: they can take turns for ever, and that is fair if
\*     each condition with a step from s has a loop too. (With one loop and a
\*     step of the same process away from s the run is not fair: GlaCanRun is
\*     true and nothing changes.)
\* The conditions are named by what they are for, <<kind, process, process>>.
\* ===========================================================================
GlaKey == <<frame, mbox, sys, status, st, result, refc, heap, halt, pgNet, lifecycle,
            gla_turn, gla_doze, gla_far, GlaCallsSeen>>
GlaHere == <<GlaKey, gla_open>>
GlaLiveView == <<view, gla_open, GlaCallsSeen>>

\* The conditions of GlaFair that the step from this state to the next is one
\* of: by `last`, and by the action itself where `last` does not tell.
\* (A kind of step that is not here counts as not certain. A process whose
\* next step is a cut is not certain to go on: GlaCanRun.)
GlaStepOf(gla_any) ==
  LET a == last'.act
      p == last'.p
      gla_if(k, gla_is) == IF gla_is THEN {<<k, NoProc, NoProc>>} ELSE {}
      gla_ran == IF GlaCutNext(p) THEN {} ELSE {<<"run", p, NoProc>>}
  IN CASE a \in {"run", "event", "reply", "recv", "receive", "timeout", "resume", "gn_resume", "started"} -> gla_ran
       \* (not the timeout of a call or of a start)
       [] a \in {"down", "fardown", "fartimeout"} -> IF sys'.ctmo # sys.ctmo THEN {} ELSE gla_ran
       [] a = "late" -> IF last'.out[1] = "alias_dropped" THEN gla_ran ELSE gla_if("late", TRUE)
       [] a \in {"signal", "killed", "erpc"} ->
            {<<"signal", x[1], x[2]>> : x \in {x \in {<<d[3], d[1]>> : d \in sys.doomed} : GlaFairSignal(x[1], x[2])}}
       [] a = "bury" -> gla_if("bury", GlaFairBury(0)) \cup gla_if("pgforget", GlaFairPgForget(0))
                          \cup gla_if("rgforget", GlaFairRgForget(0))
       [] a = "fire" -> gla_if("timer", TRUE)
       [] a = "tick" -> gla_if("tick", TRUE)
       [] a \in {"gl_decide", "gl_arrive"} -> {<<"lock", p, NoProc>>}
       [] a = "gl_down" -> gla_if("unlock", TRUE)
       [] a = "gn_write" -> {<<"name", p, NoProc>>}
       [] a = "connect" -> gla_if("connect", TRUE)
       [] a \in {"gn_nodedown", "gn_lost", "gn_cut"} -> gla_if("partition", TRUE)
       [] a = "gn_reach" -> gla_if("reach", TRUE)
       [] a \in {"gn_sync", "gn_resolve", "gn_apply", "gn_erase", "gn_insync", "gn_stuck"} -> gla_if("exchange", TRUE)
       [] a = "gn_resolved" -> gla_if("resolved", TRUE)
       [] a = "gn_down" -> gla_if("namedown", TRUE)
       [] a = "pg_sync" -> {<<"pg", p, NoProc>>}
       [] OTHER -> {}
GlaConditions ==
  {<<k, NoProc, NoProc>> : k \in {"bury", "late", "timer", "tick", "pgforget", "rgforget", "unlock", "connect",
                                  "partition", "reach", "exchange", "resolved", "namedown"}}
  \cup {<<k, p, NoProc>> : k \in {"run", "lock", "name", "pg"}, p \in Procs}
  \cup {<<"signal", p, q>> : p, q \in Procs}

\* at: the state. open: gla_open after it. away, loops: the conditions with a
\* step to another state, and to this one. said: `last` after each loop.
\* to: each step to another state, its conditions and where it leads.
GlaNoSteps == [at |-> <<>>, open |-> <<>>, away |-> {}, loops |-> {}, said |-> {}, to |-> <<>>]
\* Notes one step. (Sets of one element: TLC works them out once. The step
\* that changes nothing in a run that is over is none.)
GlaNote ==
  \E gla_at \in {GlaHere} : \E gla_to \in {GlaKey'} :
  \E g \in {IF TLCGet(5).at = gla_at THEN TLCGet(5) ELSE [GlaNoSteps EXCEPT !.at = gla_at, !.open = GlaOpenNext]} :
  \E gla_loop \in {gla_to = gla_at[1] /\ g.open = gla_open} :
    IF halt # <<>> \/ (gla_to = gla_at[1] /\ Terminal /\ Settled) THEN TLCSet(5, g)
    ELSE \E gla_what \in {GlaStepOf(0)} :
           TLCSet(5, IF gla_loop THEN [g EXCEPT !.loops = @ \cup gla_what, !.said = @ \cup {last'}]
                     ELSE [g EXCEPT !.away = @ \cup gla_what, !.to = Append(@, <<gla_what, gla_to>>)])
GlaLiveNext == GlaLiveStep /\ GlaNote /\ gla_open' = TLCGet(5).open

GlaKnown == TLCGet(5).at = GlaHere \/ Assert(FALSE, "GLA_NOTE is of another state")
GlaOpen(i) == GlaKnown /\ TLCGet(5).open[i]
GlaStays(gla_any) ==
  /\ GlaKnown
  /\ \E g \in {TLCGet(5)} : g.away = {} \/ (Cardinality(g.said) > 1 /\ g.away \subseteq g.loops)
\* (asked of a step: the note must be of the state it leaves, as in GlaStays)
GlaMet(i) ==
  GlaKnown /\ \E g \in {TLCGet(5)} :
    \/ i \notin g.away \/ i \in g.loops
    \/ \E n \in 1..Len(g.to) : i \in g.to[n][1] /\ g.to[n][2] = GlaKey'
GlaLiveFair(gla_any) ==
  \/ []<>GlaStays(0)
  \/ /\ []<><<TRUE>>_GlaHere
     /\ \A i \in GlaConditions : []<><<GlaMet(i)>>_GlaHere
