----------------------------- MODULE Highlander -----------------------------
EXTENDS MC

\* Only for the three clients in ends.exs. The prefix ends at the
\* fifth spawn. The private startup and shutdown rules follow it.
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

HlStartup ==
  IF ~Unborn(spawned5) THEN Next
  ELSE IF sys.conn # AllLinks /\ (\E p \in Clients : ~Done(p))
       THEN Next /\ last'.act = "run" /\ last'.p = HlLastClient
  ELSE IF HlMonitor THEN Next /\ last'.act = "run" /\ last'.p = spawned4
  ELSE IF HlSignal THEN Next /\ last'.act = "signal"
  ELSE IF sys.timers # {} /\ ~(Terminal /\ Settled /\ GnQuiet)
       THEN Next /\ last'.act # "fire"
  ELSE Next

\* Between the cut and the next callback. Only name servers, reconnects
\* and monitor traffic can advance here. End the reduction on delivery.
HlRest ==
  /\ Unborn(spawned5) /\ (\A c \in Clients : Done(c))
  /\ frame[spawned4].pc = "idle" /\ ~frame[spawned4].wait.w
  /\ mbox[spawned4] = <<>>
  /\ sys.gnReach = {} /\ sys.gnWrites = {}
  /\ sys.gnEx.phase # "resolve"

\* Hold the release until the first action that could see the locks.
\* A cut on a locked link can cause the locker to reconnect.
HlHold ==
  /\ sys.gnEx.phase = "unlock"
  /\ (GnChanging \/ sys.connecting # {})
  /\ ~\E c \in sys.gnCuts : GnExLocks(sys.gnEx, {c[1], c[2]})
  /\ ~\E e \in sys.conn : GnReady(e)
  /\ ~\E d \in sys.gn_in : {d[1], d[2]} = sys.gnEx.edge
  /\ ~\E d \in sys.gnFresh : GnHalfOpen(d)

\* A gone row may have to disappear before a nodedown or an
\* exchange. Leave it in place until the first potential reader.
HlKeep(e) ==
  /\ e.gone
  /\ <<e.site, NodeAt(e.pid)>> \notin sys.gnDowns
  /\ sys.gnLate = {} /\ sys.gn_ack = {} /\ sys.gn_cancel = {}
  /\ (GnChanging \/ sys.connecting # {} \/ sys.gnEx.phase = "apply")
  /\ IF sys.gnEx.phase = "apply"
     THEN /\ e.site \notin sys.gnEx.todo
          /\ \A s \in sys.gnEx.todo \cap sys.gnEx.edge :
               s # NodeAt(e.pid) \/ e.site \notin GnAdds(sys.gnEx, s)
     ELSE ~\E lk \in sys.conn : e.site \in lk /\ GnPairs(lk) \subseteq sys.gnFresh

HlOrders ==
  /\ HlStartup
  /\ IF last'.act = "gn_down" THEN
       ~(HlRest /\ \E e \in sys.gn \ sys'.gn : HlKeep(e))
     ELSE IF last'.act = "gn_sync" /\ last'.in = <<"unlock">>
          THEN ~(HlRest /\ HlHold)
          ELSE TRUE

\* Right Highlander -> private supervisor -> unnamed child. Follow the
\* start waits, since a resolver can take any of their spare slots.
HlPrivate(s) ==
  \/ frame[s].pc = "gla_started"
  \/ /\ refc[s] = 0 /\ ~frame[s].wait.w
     /\ LET f == frame[s]
            o == Settle(s, Via5(Step, s, f.pc, f.env, TAtom("ok"), HeapOf(s)), StackOf(f.ctx)).o
        IN o.tag = "sys" /\ o.op = "make_ref"

HlLocal ==
  IF ~Starting(spawned4) \/ ~Calm THEN NoProc
  ELSE LET s == frame[spawned4].wait.to
       IN IF ~Alive(s) THEN NoProc
          ELSE IF StartIdx(spawned4) > 0 THEN spawned4
          ELSE IF Starting(s)
          THEN LET child == frame[s].wait.to
               IN IF StartIdx(s) > 0 THEN s
                  ELSE IF frame[child].pc = "gla_started" THEN child ELSE NoProc
          ELSE IF HlPrivate(s) THEN s ELSE NoProc

\* A resolver could take the next slot. Never choose between births.
HlClash ==
  IF sys.gnEx.on
  THEN sys.gnEx.phase = "resolve"
  ELSE \E e \in sys.conn :
         /\ GnReady(e)
         /\ \E x, y \in sys.gn : {x.site, y.site} = e /\ x.pid # y.pid

HlLater ==
  /\ (Starting(spawned4) \/ Cardinality(FreeSpares) >= 2)
  /\ sys.gnReach = {} /\ sys.gnWrites = {}
  /\ sys.doomed = {} /\ mbox[spawned4] = <<>> /\ Quiet(spawned1)
  /\ ~(Settled /\ GnQuiet) /\ ~HlClash

\* Reopen both timer orders before the owner can issue a stop.
HlNap(s) ==
  /\ DynMod(s) = TAtom("supervisor")
  /\ LET owner == sys.par[s]
     IN Starting(owner) \/ (frame[owner].pc = "idle" /\ mbox[owner] = <<>>)
  /\ ~(Terminal /\ Settled /\ GnQuiet)

HlBirth ==
  /\ last'.act = "run"
  /\ last'.p = spawned4 \/ (Starting(spawned4) /\ last'.p = frame[spawned4].wait.to)
  /\ "start" \in DOMAIN frame'[last'.p].wait

HlTree ==
  LET p == HlLocal
  IN IF p # NoProc THEN Next /\ last'.p = p /\ last'.act \in {"started","run"}
     ELSE /\ HlOrders
          /\ IF HlBirth THEN ~HlLater
             ELSE IF last'.act = "fire" THEN ~HlNap(last'.p)
             ELSE TRUE

\* Only a Highlander with a running tree handles a conflict by stopping
\* that tree. Its own exit and any processing after supervisor death
\* remain in ordinary competition with the name servers.
HlClosing(p) ==
  /\ Alive(p)
  /\ (frame[p].pc # "idle" \/ mbox[p] # <<>>)
  /\ IsMap(st[p]) /\ HasKey(st[p], TAtom("pid"))
  /\ Alive(PidOf(MapGet(st[p], TAtom("pid"))))

\* Keep the stop handshake and receive timeouts in either order with
\* delivery to the child. The stop uses a pid, never a global name.
HlStop(p) ==
  LET s == PidOf(MapGet(st[p], TAtom("pid")))
  IN /\ Next
     /\ IF last'.p \in {p, s}
        THEN last'.act \in {"run", "recv", "receive", "timeout", "fire"}
        ELSE last'.p \in SpareSet /\ sys.par[last'.p] = s

HlNext ==
  IF Unborn(spawned5) \/ ~Calm THEN HlTree
  ELSE IF HlClosing(spawned1) THEN HlStop(spawned1)
  ELSE IF HlClosing(spawned4) THEN HlStop(spawned4)
  ELSE HlTree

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
