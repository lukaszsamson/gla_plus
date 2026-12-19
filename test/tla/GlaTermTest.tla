---------------------------- MODULE GlaTermTest ----------------------------
(* TLC's own comparisons on encoded terms: equality, set normalisation,    *)
(* function domains, state variables and symmetry. These bypass any        *)
(* operator we could write, so the encoding itself has to survive them.    *)
EXTENDS GlaTerm

CONSTANTS p1, p2

VARIABLE x

M1 == MapPutRaw(EmptyMap, TAtom("k"), TInt(1))
M2 == MapPutRaw(M1, TInt(2), TPid(p1))        \* keys of two different types
M3 == MapPutRaw(M1, TInt(2), TPid(p2))

Vals == { TInt(1), TInt(2), TAtom("ok"), TAtom("true"), Nil,
          TList(<<TInt(1), TAtom("x")>>),
          TTup(<<>>), TTup(<<TInt(1)>>), TTup(<<TAtom("x")>>),
          TTup(<<TInt(1), TAtom("x")>>), TTup(<<TTup(<<TInt(1)>>), Nil>>),
          TPid(p1), TPid(p2), TPid(<<p1, 1>>), TPid(<<p2, 1>>),
          TRef(p1, 0), TRef(p2, 0), TBin("ok"), EmptyMap, M1, M2, M3 }

ASSUME Cardinality(Vals) = 22
ASSUME TAtom("ok") \in Vals /\ TAtom("no") \notin Vals /\ TBin("ok") # TAtom("ok")
ASSUME \A u, v \in Vals : (u = v) \in BOOLEAN            \* no comparison may fail
ASSUME TTup(<<TInt(1)>>) # TTup(<<TAtom("x")>>)
ASSUME TPid(p1) # TPid(<<p1, 1>>) /\ TPid(p1) # TRef(p1, 0)

F == [v \in Vals |-> IsInt(v)]
ASSUME F[TInt(1)] /\ ~F[TPid(p1)] /\ ~F[M2]
ASSUME MapGet(M2, TInt(2)) = TPid(p1) /\ HasKey(M2, TAtom("k")) /\ ~HasKey(M2, TAtom("z"))
ASSUME MapPutRaw(M2, TInt(2), TPid(p2)) = M3
ASSUME MapPutRaw(M2, TAtom("k"), TInt(1)) = M2
ASSUME MapFromPairs(<< <<TAtom("k"), TInt(1)>> >>) = M1

ASSUME BifAdd(TInt(1), TInt(1)).v = TInt(2)
ASSUME ~BifAdd(TInt(1), TAtom("a")).ok /\ BifAdd(TInt(1), TAtom("a")).v = TAtom("badarith")
ASSUME BifAdd(TInt(MaxInt), TInt(1)).v = IntOverflow
ASSUME BifDiv(TInt(1), TInt(0)).v = TAtom("badarith")
ASSUME BifEq(TInt(1), TAtom("ok")).v = False /\ BifEq(M1, M1).v = True
ASSUME BifElement(TInt(2), TTup(<<TInt(1), TAtom("x")>>)).v = TAtom("x")
ASSUME ~BifElement(TInt(3), TTup(<<TInt(1)>>)).ok
ASSUME BifCons(TInt(0), Nil).v = TList(<<TInt(0)>>)
\* an improper list, and what its cells are
ASSUME BifCons(TInt(0), TInt(1)).v = TImp(<<TInt(0)>>, TInt(1))
ASSUME BifCons(TInt(9), TImp(<<TInt(0)>>, TInt(1))).v = TImp(<<TInt(9), TInt(0)>>, TInt(1))
ASSUME Tl(TImp(<<TInt(9), TInt(0)>>, TInt(1))) = TImp(<<TInt(0)>>, TInt(1))
ASSUME Tl(TImp(<<TInt(0)>>, TInt(1))) = TInt(1) /\ IsCons(TImp(<<TInt(0)>>, TInt(1)))

(* Mixed terms in a state variable, across a real next-state relation. *)
Init == x = TInt(1)
Next == x' \in Vals
Inv  == x \in Vals
Sym  == Permutations({p1, p2})
=============================================================================
