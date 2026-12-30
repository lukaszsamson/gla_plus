--------------------------- MODULE step216_props ---------------------------
EXTENDS GlaKernel
(* An invariant about the step that led to a state: `last` is not in the   *)
(* VIEW of other checks.                                                   *)
Step216NoDefault == ~(last.act = "recv" /\ last.loc = "use GenServer default" /\ last.out[1] = "ret")
=============================================================================
