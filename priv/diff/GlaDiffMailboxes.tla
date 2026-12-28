------------------------ MODULE GlaDiffMailboxes ------------------------
EXTENDS GlaKernel

(* Only clients can send. A sender outside the trial's barrier could send
   after a snapshot. Check this throughout the run, including before a
   worker exits or a pending timer fires. *)
GlaDiffNoWorkers == \A p \in SpareSet : Unborn(p)
GlaDiffNoTimers == sys.timers = {}
GlaDiffNoExits == \A p \in Clients : Alive(p)

(* Preserve the actual receive terms. The property view abbreviates
   protocol messages, e.g. a cast and an ordinary {cast, request}. *)
TerminalObs ==
  [c \in Clients |-> <<Result(c), [i \in 1..Len(mbox[c]) |-> AsTerm(mbox[c][i]) ]>>]
========================================================================
