\* ===========================================================================
\* GlaOperations: what the operations marked with GlaPlus.Operation leave
\* behind, for GlaPlus.Laws.resources_released/2 (step 205). Pasted into MC.tla
\* of a scenario with a law of operations and of no other.
\*
\* A process has the names of the operations it is in, the innermost first, in
\* its dictionary under GlaOpKey. The mark is written in a step that ends with
\* make_ref (GlaPlus.Operation), so what the operation makes comes in later
\* steps than its beginning, and what follows it in later steps than its end.
\*
\* gla_ops[p] is the sequence of the operations of p, in the order they began:
\*   gla_name     its name
\*   gla_from, gla_to    the counter of p's references at its beginning and
\*                end (gla_to = -1: it still runs). A reference is never used
\*                again, so a monitor, an alias or a timer of p with a number
\*                between the two was made by the operation, and a message
\*                with such a reference answers something it asked
\*   gla_tab, gla_tabto  the same for the ids of the tables p creates
\*   gla_made     what has no number: <<"links", q>>, <<"processes", q>>,
\*                <<"names", <<name, q>>>> that came to be in a step of p, and
\*                <<"messages", msg>> of a timer of the operation that has
\*                fired. Only what is still there is kept, so what is given
\*                back adds no states.
\* ===========================================================================
VARIABLE gla_ops
GlaOpKey == TAtom("gla_operation")
GlaOpStack(p) == IF Alive(p) /\ GlaOpKey \in DOMAIN heap[p].pd /\ IsList(heap[p].pd[GlaOpKey]) THEN heap[p].pd[GlaOpKey].l ELSE <<>>
GlaOpRuns(e) == e.gla_to = -1
GlaOpNumber(e, n) == n >= e.gla_from /\ (GlaOpRuns(e) \/ n < e.gla_to)

\* the names p's node has given: registered ones and entries of registries
GlaOpNames == {<<e[1], e[2]>> : e \in sys.reg} \cup {<<TTup(<<e.reg, e.key>>), e.pid>> : e \in RgView}
GlaOpExit(p, q) == \E i \in 1..Len(mbox[p]) : mbox[p][i].k = "info" /\ IsTagged(mbox[p][i].msg, 3, "EXIT") /\ Elem(mbox[p][i].msg, 2) = TPid(q)
GlaOpInfo(p, msg) == Cardinality({i \in 1..Len(mbox[p]) : mbox[p][i].k = "info" /\ mbox[p][i].msg = msg})

\* whether something of gla_made is still there, or its message on its way
GlaOpThere(p, x) ==
  CASE x[1] = "links" -> Alive(p) /\ (x[2] \in LinkedTo(p) \/ GlaOpExit(p, x[2]) \/ \E d \in sys.doomed : d[1] = p /\ d[3] = x[2])
    [] x[1] = "processes" -> Alive(x[2])
    [] x[1] = "names" -> Alive(p) /\ Alive(x[2][2]) /\ x[2] \in GlaOpNames
    [] OTHER -> Alive(p) /\ GlaOpInfo(p, x[2]) > 0

\* what a step of p itself has made (the name of a process that it started
\* goes with that process)
GlaOpNew(p) ==
  IF last'.p # p THEN {}
  ELSE {<<"links", q>> : q \in LinkedTo(p)' \ LinkedTo(p)}
       \cup {<<"processes", q>> : q \in {q \in SpareSet : Unborn(q) /\ Alive(q)'}}
       \cup {<<"names", e>> : e \in {e \in GlaOpNames' \ GlaOpNames : Alive(e[2])}}
\* the messages of timers of the operation that this step brings to p
GlaOpFired(p, e) ==
  {<<"messages", t.msg>> : t \in {t \in sys.timers : t.ref[1] = p /\ GlaOpNumber(e, t.ref[2])
                                    /\ ~(\E u \in sys'.timers : u.ref = t.ref /\ ~u.done)
                                    /\ GlaOpInfo(p, t.msg)' > GlaOpInfo(p, t.msg)}}

GlaOpAfter(p, e, gla_ends) ==
  LET made == e.gla_made \cup (IF GlaOpRuns(e) THEN GlaOpNew(p) ELSE {}) \cup GlaOpFired(p, e)
  IN  [e EXCEPT !.gla_made = {x \in made : GlaOpThere(p, x)'},
                !.gla_to = IF gla_ends THEN refc'[p] ELSE @,
                !.gla_tabto = IF gla_ends THEN heap'[p].next ELSE @]
GlaOpNext(p) ==
  LET was   == gla_ops[p]
      now   == GlaOpStack(p)'
      runs  == {i \in 1..Len(was) : GlaOpRuns(was[i])}
      \* (how many operations the i-th one is inside of, itself counted)
      depth(i) == Cardinality({j \in runs : j <= i})
  IN  IF was = <<>> /\ now = <<>> THEN was
      \* (a process that ended in an operation did not complete it)
      ELSE IF ~Alive(p)' THEN [i \in 1..Len(SelectSeq(was, LAMBDA e : ~GlaOpRuns(e))) |->
                                 GlaOpAfter(p, SelectSeq(was, LAMBDA e : ~GlaOpRuns(e))[i], FALSE)]
      ELSE LET kept == [i \in 1..Len(was) |-> GlaOpAfter(p, was[i], i \in runs /\ depth(i) > Len(now))]
           IN  IF Len(now) <= Cardinality(runs) THEN kept
               ELSE Append(kept, [gla_name |-> now[1], gla_from |-> refc'[p], gla_to |-> -1,
                                  gla_tab |-> heap'[p].next, gla_tabto |-> -1, gla_made |-> {}])

\* whether a term has a reference of the operation in it
RECURSIVE GlaOpRefIn(_, _, _)
GlaOpRefIn(v, p, e) ==
  \/ IsRef(v) /\ RefOf(v)[1] = p /\ GlaOpNumber(e, RefOf(v)[2])
  \/ IsTuple(v) /\ \E i \in 1..Len(v.t) : GlaOpRefIn(v.t[i], p, e)
  \/ IsList(v) /\ \E i \in 1..Len(v.l) : GlaOpRefIn(v.l[i], p, e)
  \/ IsImp(v) /\ (GlaOpRefIn(v.it, p, e) \/ \E i \in 1..Len(v.il) : GlaOpRefIn(v.il[i], p, e))
  \/ IsMap(v) /\ \E k \in DOMAIN v.m : GlaOpRefIn(k, p, e) \/ GlaOpRefIn(v.m[k], p, e)
GlaOpAnswers(m, p, e) ==
  CASE m.k = "info" -> GlaOpRefIn(m.msg, p, e)
    [] m.k = "reply" -> Len(m.ref) = 2 /\ m.ref[1] = p /\ GlaOpNumber(e, m.ref[2])
    [] m.k \in {"cast", "call"} -> GlaOpRefIn(m.req, p, e)
    [] OTHER -> FALSE

\* what is left of an operation that is over: <<kind, term>>
GlaOpLeftOf(p, e) ==
  IF GlaOpRuns(e) THEN {}
  ELSE {<<"processes", TPid(x[2])>> : x \in {x \in e.gla_made : x[1] = "processes" /\ Alive(x[2])}}
       \cup IF ~Alive(p) THEN {}
       ELSE {<<"monitors", TRef(p, m.ref[2])>> : m \in {m \in sys.mons : m.by = p /\ GlaOpNumber(e, m.ref[2])}}
            \* (a monitor of a process of another node that has not arrived there.
            \* With async_signals: a shorter entry says that the signal is on its
            \* way, and the monitor is in sys.mons)
            \cup {<<"monitors", d[2]>> : d \in {d \in sys.doomed : Len(d) = 7 /\ d[4] = "monitor" /\ d[3] = p /\ GlaOpNumber(e, RefOf(d[2])[2])}}
            \cup {<<"aliases", TRef(p, a.ref[2])>> : a \in {a \in sys.als : a.ref[1] = p /\ GlaOpNumber(e, a.ref[2])}}
            \cup {<<"timers", TRef(p, t.ref[2])>> : t \in {t \in sys.timers : t.ref[1] = p /\ GlaOpNumber(e, t.ref[2]) /\ ~t.done /\ ~t.fly /\ ~t.gone /\ TimerHas(t)}}
            \cup {<<"tables", t>> : t \in {t \in DOMAIN heap[p].tabs :
                    LET gla_id == heap[p].tabs[t].id.e IN gla_id[1] = p /\ gla_id[2] >= e.gla_tab /\ gla_id[2] < e.gla_tabto}}
            \cup {<<"links", TPid(x[2])>> : x \in {x \in e.gla_made : x[1] = "links" /\ x[2] \in LinkedTo(p)}}
            \cup {<<"names", x[2][1]>> : x \in {x \in e.gla_made : x[1] = "names"}}
            \cup {<<"messages", x[2]>> : x \in {x \in e.gla_made : x[1] = "messages"}}
            \* (a message through an alias that has ended is dropped or taken in
            \* later, AliasDrop: it is in the mailbox once it was taken in)
            \cup {<<"messages", AsTerm(mbox[p][i])>> : i \in {i \in {i \in 1..Len(mbox[p]) : ~Unseen(mbox[p][i])} :
                    \/ GlaOpAnswers(mbox[p][i], p, e)
                    \/ \E x \in e.gla_made : x[1] = "links" /\ mbox[p][i].k = "info" /\ IsTagged(mbox[p][i].msg, 3, "EXIT")
                                             /\ Elem(mbox[p][i].msg, 2) = TPid(x[2])}}
\* view.gla_left: [{process, operation, kind, what}]; view.gla_completed: [{process, operation}]
GlaOpLeft == TList(NodeSeq(UNION {UNION {{TTup(<<TPid(p), gla_ops[p][i].gla_name, TAtom(x[1]), x[2]>>) :
                                             x \in GlaOpLeftOf(p, gla_ops[p][i])} : i \in 1..Len(gla_ops[p])} : p \in Procs}))
GlaOpCompleted == TList(NodeSeq(UNION {{TTup(<<TPid(p), gla_ops[p][i].gla_name>>) :
                                          i \in {i \in 1..Len(gla_ops[p]) : ~GlaOpRuns(gla_ops[p][i])}} : p \in {p \in Procs : Alive(p)}}))
GlaOpsInit == gla_ops = [p \in Procs |-> <<>>]
GlaOpsAfter == gla_ops' = [p \in Procs |-> GlaOpNext(p)]
