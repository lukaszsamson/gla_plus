\* ===========================================================================
\* GlaOwed: which request is still to be answered, for GlaPlus.Laws.answered/1
\* (step 203). Pasted into MC.tla of a scenario with that law and of no other.
\* It comes after
\*   GlaOwedPairs   the pairs <<server, caller>> of the law
\*
\* A state says of the call that a process waits in now whether it is taken or
\* answered (GlaCallOf). It does not say that an earlier one never was. So this
\* variable has, for each pair, the reference of a request that the server owes
\* the caller, or <<>>. References are not used again (refc), and a process
\* waits in one call at a time, so one is enough: once a call is over without
\* an answer its request stays here, and no answer to another takes it away.
\* Only the end of the caller does.
\* While every request is answered the variable adds no states: it says of the
\* call the caller waits in what the rest of the state says too.
\* ===========================================================================
VARIABLE gla_owed
GlaOwedCall(gla_s, gla_c) == Calling(gla_c) /\ frame[gla_c].wait.to = gla_s
\* No cut has ended the call of gla_c (it takes the monitor at once; the caller
\* hears of it later). A request that is taken after that is none of the law.
GlaOwedOn(gla_c) == ~FarWait(gla_c) \/ \E gla_m \in sys.mons : gla_m.ref = frame[gla_c].wait.ref
GlaOwedNext(gla_s, gla_c) ==
  LET gla_was == gla_owed[<<gla_s, gla_c>>]
  IN IF ~Alive(gla_c)' THEN <<>>
     ELSE IF gla_was # <<>> /\ ~(Calling(gla_c)' /\ frame'[gla_c].wait.ref = gla_was) THEN gla_was
     \* a call that times out is not answered: also one that the server has
     \* not taken yet, or whose answer comes too late
     ELSE IF GlaOwedCall(gla_s, gla_c) /\ last'.p = gla_c /\ sys'.ctmo # sys.ctmo THEN frame[gla_c].wait.ref
     ELSE IF ~GlaOwedCall(gla_s, gla_c)' THEN gla_was
     \* (one element: TLC works out GlaCallOf once)
     ELSE CHOOSE gla_x \in {CASE gla_is = TTup(<<TAtom("answered"), TPid(gla_s)>>) -> <<>>
                             [] gla_is = TTup(<<TAtom("taken"), TPid(gla_s)>>) -> frame'[gla_c].wait.ref
                             \* (taken in the very step in which the link goes)
                             [] OTHER -> IF GlaOwedCall(gla_s, gla_c) /\ GlaOwedOn(gla_c)
                                            /\ GlaTookAndDied(gla_s, frame[gla_c].wait.ref)'
                                         THEN frame'[gla_c].wait.ref ELSE gla_was
                             : gla_is \in {GlaCallOf(gla_c)'}} : TRUE
GlaOwedInit == Init /\ gla_owed = [gla_x \in GlaOwedPairs |-> <<>>]
GlaOwedStep == Next /\ gla_owed' = [gla_x \in GlaOwedPairs |-> GlaOwedNext(gla_x[1], gla_x[2])]
