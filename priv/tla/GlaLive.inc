\* ===========================================================================
\* GlaLive: `eventually:` and `leads_to:` of a program with many states (step
\* 201). Pasted into GlaLive.tla, which extends MC and is read only by the
\* checks of its own configs. It comes after
\*   VARIABLES gla_open, for each entry: what it asks for is still to come
\*             gla_no    a number that tells the steps of a state apart (below)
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
\* TLC asks each of the 13 + 4n + n^2 conditions of each step. What the step
\* meets is worked out for the first of them (step 208). The others know the step
\* by gla_no: a step has the number of its state and one more for each step noted
\* so far, so no two steps of one note have the same, and none has the number
\* of the state it leaves. gla_no is not in the VIEW and no action reads it. It
\* must not depend on the order in which TLC came to the states: TLC works
\* out the last step of a trace again and looks for an equal state, gla_no too.
\* TLC asks GlaStays, so GlaKnown, of each state before it asks of its steps.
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
GlaKey == <<frame, mbox, GlaSysSeen, status, st, result, refc, heap, halt, pgNet, lifecycle,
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
       [] a \in {"gn_resolved", "gn_abort"} -> gla_if("resolved", TRUE)
       [] a = "gn_down" -> gla_if("namedown", TRUE)
       [] a \in {"pg_sync", "pg_ends"} -> {<<"pg", p, NoProc>>}
       [] OTHER -> {}
GlaConditions ==
  {<<k, NoProc, NoProc>> : k \in {"bury", "late", "timer", "tick", "pgforget", "rgforget", "unlock", "connect",
                                  "partition", "reach", "exchange", "resolved", "namedown"}}
  \cup {<<k, p, NoProc>> : k \in {"run", "lock", "name", "pg"}, p \in Procs}
  \cup {<<"signal", p, q>> : p, q \in Procs}

\* at: the state. open: gla_open after it. away, loops: the conditions with a
\* step to another state, and to this one. said: `last` after each loop.
\* to: each step to another state, its conditions and where it leads.
GlaNoSteps == [gla_of |-> 0, at |-> <<>>, open |-> <<>>, away |-> {}, loops |-> {}, said |-> {}, to |-> <<>>]
\* (The new names are in no state on purpose: TLC orders the fields of all records
\* by where it first reads a name, and the fingerprints of the states and which
\* of several wrong runs it finds first follow from that.)
GlaNoAnswer == [gla_from |-> 1, gla_to |-> 0, gla_moves |-> FALSE, gla_unmet |-> {}] \* (of no step)
\* A new note: once for each state, before its steps. Register 6: what the last
\* step that was asked about meets. Register 7: the number of the last step.
GlaNoteBegins ==
  /\ \E gla_at \in {GlaHere} : TLCSet(5, [GlaNoSteps EXCEPT !.at = gla_at, !.gla_of = gla_no, !.open = GlaOpenNext])
  /\ TLCSet(6, GlaNoAnswer) /\ TLCSet(7, gla_no)
\* Notes one step. (Sets of one element: TLC works them out once. The step
\* that changes nothing in a run that is over is none.)
GlaNote ==
  \E g \in {TLCGet(5)} : \E gla_to \in {GlaKey'} :
  \E gla_loop \in {gla_to = g.at[1] /\ g.open = gla_open} :
    IF halt # <<>> \/ (gla_to = g.at[1] /\ Terminal /\ Settled) THEN TRUE
    ELSE \E gla_what \in {GlaStepOf(0)} :
           TLCSet(5, IF gla_loop THEN [g EXCEPT !.loops = @ \cup gla_what, !.said = @ \cup {last'}]
                     ELSE [g EXCEPT !.away = @ \cup gla_what, !.to = Append(@, <<gla_what, gla_to>>)])
GlaLiveNext ==
  /\ GlaNoteBegins /\ GlaLiveStep /\ GlaNote /\ gla_open' = TLCGet(5).open
  /\ TLCSet(7, TLCGet(7) + 1) /\ gla_no' = TLCGet(7)

GlaKnown == TLCGet(5).at = GlaHere \/ Assert(FALSE, "GLA_NOTE is of another state")
GlaOpen(i) == GlaKnown /\ TLCGet(5).open[i]
GlaStays(gla_any) ==
  /\ GlaKnown
  /\ \E g \in {TLCGet(5)} : g.away = {} \/ (Cardinality(g.said) > 1 /\ g.away \subseteq g.loops)
\* The conditions that the step from this state to the next does not meet: all
\* of them if it changes nothing. Worked out for the first condition that is
\* asked of a step and kept in register 6 for the others. (The note must be of
\* the state the step leaves, as in GlaStays.)
GlaUnmet ==
  \* (one element: TLC works out the key once)
  UNION {(g.away \ g.loops) \ UNION {g.to[n][1] : n \in {n \in 1..Len(g.to) : g.to[n][2] = gla_key}}
         : g \in {TLCGet(5)}, gla_key \in {GlaKey'}}
GlaAnswered ==
  \/ TLCGet(6).gla_to = gla_no' /\ TLCGet(6).gla_from = gla_no
  \/ /\ TLCGet(5).gla_of = gla_no \/ Assert(FALSE, "GLA_NOTE is of another state")
     /\ TLCSet(6, IF GlaHere' = GlaHere THEN [gla_from |-> gla_no, gla_to |-> gla_no', gla_moves |-> FALSE, gla_unmet |-> GlaConditions]
                  ELSE [gla_from |-> gla_no, gla_to |-> gla_no', gla_moves |-> TRUE, gla_unmet |-> GlaUnmet])
GlaMoves(gla_any) == GlaAnswered /\ TLCGet(6).gla_moves
GlaMet(i) == GlaAnswered /\ i \notin TLCGet(6).gla_unmet
GlaLiveFair(gla_any) ==
  \/ []<>GlaStays(0)
  \/ /\ []<><<GlaMoves(0)>>_gla_no
     /\ \A i \in GlaConditions : []<><<GlaMet(i)>>_gla_no
