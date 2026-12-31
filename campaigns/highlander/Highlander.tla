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
=============================================================================
