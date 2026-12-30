------------------------ MODULE GlaDiffResources ------------------------
EXTENDS GlaKernel

(* All clients park after returning. Only references to other clients
   have a stable identity on both sides. A named monitor can outlive
   the mapping from a name to its pid. *)
GlaDiffNoWorkers == \A p \in SpareSet : Unborn(p)
GlaDiffNoTimers == sys.timers = {}
GlaDiffNoExits == \A p \in Clients : Alive(p)
GlaDiffDirectMonitors ==
  \A m \in sys.mons : m.by \in Clients /\ m.of \in Clients /\ IsPid(m.obj)

TerminalObs ==
  [c \in Clients |->
    <<Result(c), Cardinality(DOMAIN heap[c].tabs),
      [q \in Clients |->
        <<q \in LinkedTo(c), Cardinality({m \in sys.mons : m.by = c /\ m.of = q})>>]>>]
========================================================================
