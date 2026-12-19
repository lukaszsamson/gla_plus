-------------------------- MODULE global_calls ---------------------------
EXTENDS GlaKernel

(* A single caller of set_lock/3 can have two requests on the wire. *)
SerialLocks == Cardinality({x \in sys.glCalls : x.phase = "sent" /\ x.site # NodeAt(x.by)}) <= 1
==========================================================================
