\* ===========================================================================
\* GlaOwners: what GlaPlus.Laws.no_orphan_workers/3 and covers_workers/2 look
\* at beside the rest of the view (step 212). Pasted into MC.tla of a scenario
\* with one of them and of no other. No variable: it adds no states.
\*
\*   view.registered  %{name => pid}, with nodes: %{{name, node} => pid}: the
\*                    names that were registered during the run, of living
\*                    processes (those of the scenario are in view.pids)
\*   view.states      %{pid => state} of every living server and gen_statem
\*   view.tables      %{table => rows}, by name ({name, node} with nodes:) or,
\*                    of a table without a name, by reference
\*   view.gla_busy    the living processes that are in the middle of something,
\*                    and the dead ones whose end is still to be told
\* ===========================================================================
GlaOwnerNames ==
  LET rows == {e \in sys.reg : Alive(e[2])}
      key(e) == IF GlaNodes = {} THEN e[1] ELSE TTup(<<e[1], NodeAt(e[2])>>)
  IN  TMap([k \in {key(e) : e \in rows} |-> TPid((CHOOSE e \in rows : key(e) = k)[2])])
GlaOwnerStates ==
  LET ps == {p \in Procs : Alive(p) /\ st[p] # NoneT}
  IN  TMap([k \in {TPid(p) : p \in ps} |-> st[PidOf(k)]])
GlaOwnerTables ==
  LET rows == UNION {{<<IF GlaNodes # {} /\ IsAtom(t) THEN TTup(<<t, NodeAt(q)>>) ELSE t, q, t>> :
                         t \in DOMAIN heap[q].tabs} : q \in Procs}
  IN  TMap([k \in {x[1] : x \in rows} |->
              LET x == CHOOSE x \in rows : x[1] = k IN TList(heap[x[2]].tabs[x[3]].objs)])
\* A process is at rest when it waits for its next message and there is none:
\* a server between two callbacks, another process in a receive without
\* `after`. It is not while a message or a signal is on its way to it, nor
\* while the end of a process it is linked to or monitors is still to be told.
GlaOwnerWaits(p) ==
  \/ Quiet(p)
  \/ ~IsServer(p) /\ ~IsStatem(p) /\ Receiving(p) /\ frame[p].wait.after = TAtom("infinity") /\ RecvIdx(p) = 0
GlaOwnerNews(p) ==
  \/ \E d \in sys.doomed : d[1] = p \/ (d[3] = p /\ d[4] = "monitor")
  \/ \E q \in Procs : /\ ~Alive(q)
                      /\ \/ {p, q} \in sys.links \/ <<p, q>> \in sys.flk \/ <<q, p>> \in sys.flk
                         \/ \E m \in sys.mons : m.by = p /\ m.of = q
\* The end of p is still to be told, or somebody who was told ends for it: a
\* worker that was linked to its owner is no orphan while its exit signal is on
\* its way, in its mailbox, or while it runs terminate/2.
GlaOwnerEnds(p) ==
  /\ ~Alive(p) /\ ~Unborn(p)
  /\ \/ Unburied(p) \/ \E d \in sys.doomed : d[3] = p
     \/ \E q \in SpareSet :
          /\ Alive(q)
          /\ \/ frame[q].pc = "term" \/ frame[q].ctx.k = "term"
             \/ \E i \in 1..Len(mbox[q]) :
                  /\ mbox[q][i].k = "info"
                  /\ \/ IsTagged(mbox[q][i].msg, 3, "EXIT") /\ Elem(mbox[q][i].msg, 2) = TPid(p)
                     \/ IsTagged(mbox[q][i].msg, 5, "DOWN") /\ Elem(mbox[q][i].msg, 4) = TPid(p)
GlaOwnerBusy ==
  TList(NodeSeq({TPid(p) : p \in {p \in Procs : GlaOwnerEnds(p) \/ (Alive(p) /\ (~GlaOwnerWaits(p) \/ GlaOwnerNews(p)))}}))
