----------------------------- MODULE Highlander -----------------------------
EXTENDS MC

\* Only for the three clients in ends.exs. The fifth spawn is either a
\* supervisor or a resolver. Allow every order from that point onward.
HlLastClient == CHOOSE q \in Clients : ~Done(q)

HlMonitor ==
  /\ ~Unborn(spawned4)
  /\ frame[spawned4].ctx.k = "info"
  /\ "gla_choice" \in DOMAIN frame[spawned4].env
  /\ IsRef(frame[spawned4].env.gla_choice)
  /\ ~frame[spawned4].wait.w
  /\ Calm

HlSignal ==
  /\ Cardinality(sys.doomed) = 1
  /\ \E d \in sys.doomed :
       /\ {NodeAt(d[1]), NodeAt(d[3])} \notin sys.connecting
       /\ IF d[4] = "monitor"
          THEN /\ d[1] = spawned1 /\ d[3] = spawned4 /\ d[5] < GlaGap
               /\ Len(d) = 7 /\ d[7] = {}
          ELSE d[4] = "cutdown" /\ d[1] = spawned4

HlNext ==
  IF ~Unborn(spawned5) THEN Next
  ELSE IF sys.conn # AllLinks /\ (\E p \in Clients : ~Done(p))
       THEN Next /\ last'.act = "run" /\ last'.p = HlLastClient
  ELSE IF HlMonitor THEN Next /\ last'.act = "run" /\ last'.p = spawned4
  ELSE IF HlSignal THEN Next /\ last'.act = "signal"
  ELSE IF sys.timers # {} /\ ~(Terminal /\ Settled /\ GnQuiet)
       THEN Next /\ last'.act # "fire"
  ELSE Next

\* For the alive observation only. The slots of GlaKernel!view used
\* below are st (2), refc (6) and GlaSysSeen (8). Change only the key
\* TLC compares. Keep the actual states, including their monitor ids.
HlSessions(s) ==
  IF Cardinality(s.gn_quit) = 0 THEN [s EXCEPT !.gn_packed = FALSE]
  ELSE [s EXCEPT !.gn_packed = FALSE,
                 !.gn_quit = {d \in @ : <<d[2], d[1]>> \in s.gnFresh}]

HlWatch(i) ==
  {[by |-> spawned4, of |-> spawned1, obj |-> TPid(spawned1), ref |-> <<spawned4, i>>]}

HlWatching ==
  /\ refc[spawned4] > 1
  /\ Unborn(spawned5)
  /\ frame[spawned4].pc = "idle"
  /\ mbox[spawned4] = <<>> /\ sys.doomed = {}
  /\ sys.mons = HlWatch(refc[spawned4] - 1)

HlView ==
  IF ~Done(third) THEN view
  ELSE IF HlWatching
       THEN [view EXCEPT ![2][spawned4].m[TAtom("ref")] = TRef(spawned4, 0),
                         ![6][spawned4] = 1,
                         ![8] = [HlSessions(@) EXCEPT !.mons = HlWatch(0)]]
       ELSE [view EXCEPT ![8] = HlSessions(@)]
=============================================================================
