\* ===========================================================================
\* GlaMembers: what GlaPlus.Laws.membership_consistent/4 and
\* covers_membership/4 look at beside the rest of the view (step 221).
\* Pasted into MC.tla behind GlaOwners.inc, of a scenario with one of them
\* and of no other. No variable: it adds no states.
\*
\*   view.gla_settled  every process is at rest (GlaOwnerBusy), no message or
\*                     signal is on its way, the scopes of :pg have handled
\*                     what they were told, and every two nodes that are up
\*                     are linked
\* ===========================================================================
GlaMembersLinked ==
  \A gla_a \in GlaNodes \ sys.down : \A gla_b \in GlaNodes \ sys.down :
    gla_a = gla_b \/ {gla_a, gla_b} \in sys.conn
GlaMembersSettled ==
  /\ GlaMembersLinked
  /\ \/ Ended
     \/ /\ Settled /\ GnQuiet /\ GlaOwnerBusy = TList(<<>>)
        /\ \A gla_q \in DOMAIN pgNet : PgIdle(gla_q)
        /\ \A gla_e \in sys.pg : Alive(gla_e[3])
        /\ \A gla_e \in sys.rgp : Alive(gla_e.pid)
