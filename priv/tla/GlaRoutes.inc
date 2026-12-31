\* ===========================================================================
\* GlaRoutes: which operations sent something to an owner that was retired
\* before they began, for GlaPlus.Laws.no_stale_routing/2 (step 205). Pasted
\* into MC.tla after GlaOperations.inc, of a scenario with that law only, in
\* two parts: what the view has, and after the view the rest, which uses
\*   GlaOwnersNow   the pairs <<key, process>> that the law's function returns
\* The first part uses
\*   GlaGivenNames  the pairs <<name, process>> of the scenario's registered:
\*
\*   gla_owned      the pairs that function has returned in some state before
\*   gla_routes     for each process the operations it is in, the outermost
\*                  first: the retired owners of the operation's key when it
\*                  began, and whether the key had a living owner then
\*   gla_stale      what the law looks for: <<process, operation, retired
\*                  owner, whether it was alive, whether there was another>>
\* ===========================================================================
VARIABLES gla_owned, gla_routes, gla_stale
\* what the law's function has to return
GlaOwnersOk(v) == IsList(v) /\ \A i \in 1..Len(v.l) : IsTup(v.l[i], 2) /\ IsPid(v.l[i].t[2]) /\ PidOf(v.l[i].t[2]) \in Procs
\* view.gla_stale: [{process, operation, retired owner, taken | lost, replaced?}]
GlaStaleSeen == TList(NodeSeq({TTup(<<TPid(x[1]), x[2], TPid(x[3]), TAtom(IF x[4] THEN "taken" ELSE "lost"), GlaBool(x[5])>>) : x \in gla_stale}))
\* view.names and view.tables, for the function that says who owns what
GlaRouteNames ==
  LET rows == GlaOpNames \cup {e \in GlaGivenNames : Alive(e[2]) /\ ~\E x \in sys.reg : x[1] = e[1]}
      gla_of(n) == {e[2] : e \in {e \in rows : e[1] = n}}
  IN  TMap([n \in {e[1] : e \in rows} |->
              TPid(IF \E q \in gla_of(n) : Alive(q) THEN CHOOSE q \in gla_of(n) : Alive(q) ELSE CHOOSE q \in gla_of(n) : TRUE)])
GlaRouteTables == TMap([t \in TabIds |-> TList(AllTabs[t].objs)])
\* ------------------------------ after the view ------------------------------
\* TLC keeps what it has worked out only for the state a step starts from: at
\* the next state it would work out the parts of the law's function again for
\* each use, which has no end with a large function. So every step asks about
\* the state it starts from: the operation that a step began (gla_new) gets
\* its retired owners in the step after, before that step's messages are looked
\* at. Nothing is between the two.
GlaRouteFilled(r, gla_now, gla_had) ==
  LET key  == IF IsTup(r.gla_name, 2) THEN Elem(r.gla_name, 2) ELSE r.gla_name
      gla_held == {e[2] : e \in {e \in gla_now : e[1] = key /\ Alive(e[2])}}
  \* (an owner that has the key again is none of before: a request that goes to
  \* it has looked it up in time, also if it gives the key up once more)
  IN IF ~r.gla_new THEN (IF r.gla_retired \cap gla_held = {} THEN r ELSE [r EXCEPT !.gla_retired = @ \ gla_held])
     ELSE [gla_name |-> r.gla_name, gla_new |-> FALSE, gla_other |-> gla_held # {},
           gla_retired |-> {e[2] : e \in {e \in gla_had : e[1] = key}} \ gla_held]
GlaRouteNext(p, was) ==
  LET gla_now == Len(GlaOpStack(p))'
  IN  IF gla_now <= Len(was) THEN SubSeq(was, 1, gla_now)
      ELSE Append(was, [gla_name |-> GlaOpStack(p)'[1], gla_new |-> TRUE, gla_other |-> FALSE,
                        gla_retired |-> {}])
\* who the step of p sent a message or a request to, dead or alive
GlaRoutedTo(p) ==
  IF last'.p # p \/ Len(last'.out) < 2 \/ last'.out[1] \notin {"call", "cast", "send"} THEN NoProc
  ELSE IF last'.out[1] = "send" THEN MailDest(p, [tag |-> "send", to |-> last'.out[2]])
  ELSE ServerAt(p, last'.out[2])
GlaStaleOf(p, was) ==
  LET q == GlaRoutedTo(p)
  IN  IF was = <<>> \/ q = NoProc THEN {}
      ELSE {<<p, was[i].gla_name, q, Alive(q), was[i].gla_other>> :
              i \in {i \in 1..Len(was) : q \in was[i].gla_retired}}
\* (gla_stale first: it is in the view that GlaOwnersNow reads)
GlaRoutesInit == gla_stale = {} /\ gla_owned = {} /\ gla_routes = [p \in Procs |-> <<>>]
GlaRoutesAfter ==
  \E gla_now \in {GlaOwnersNow} :
  \E gla_all \in {gla_owned \cup gla_now} :
  \E gla_was \in {[p \in Procs |-> [i \in 1..Len(gla_routes[p]) |->
                                    GlaRouteFilled(gla_routes[p][i], gla_now, gla_all)]]} :
    /\ gla_stale' = gla_stale \cup UNION {GlaStaleOf(p, gla_was[p]) : p \in Procs}
    /\ gla_owned' = gla_all
    /\ gla_routes' = [p \in Procs |-> GlaRouteNext(p, gla_was[p])]
