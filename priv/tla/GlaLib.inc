\* ===========================================================================
\* GlaLib: pasted into every generated GlaCode module. It needs three
\* generated definitions that come before it:
\*   AtomRank(s)   position of an atom in Erlang's atom order
\*   PidRank(p)    an order on the scenario's processes
\*   ApplyFun(self, f, args, h)   calls a closure; declared RECURSIVE above
\* ===========================================================================

\* ---- Erlang term order ----------------------------------------------------
\* number < atom < reference < fun < pid < tuple < map < list < bitstring
RECURSIVE TermLess(_, _), SeqLess(_, _), SortTermSet(_), InsertSorted(_, _), SortTerms(_)

TypeRank(x) == CASE IsInt(x) -> 1 [] IsAtom(x) -> 2 [] IsRef(x) -> 3 [] IsFun(x) -> 4
                 [] IsPid(x) -> 6 [] IsTuple(x) -> 7 [] IsMap(x) -> 8 [] IsList(x) -> 9
                 [] OTHER -> 10

SeqLess(s, u) ==
  IF s = <<>> THEN u # <<>>
  ELSE IF u = <<>> THEN FALSE
  ELSE IF Head(s) = Head(u) THEN SeqLess(Tail(s), Tail(u))
  ELSE TermLess(Head(s), Head(u))

SortTermSet(S) ==
  IF S = {} THEN <<>>
  ELSE LET least == CHOOSE x \in S : \A y \in S : x = y \/ TermLess(x, y)
       IN  <<least>> \o SortTermSet(S \ {least})

TermLess(a, b) ==
  IF TypeRank(a) # TypeRank(b) THEN TypeRank(a) < TypeRank(b)
  ELSE CASE IsInt(a)   -> a.i < b.i
         [] IsAtom(a)  -> AtomRank(a.a) < AtomRank(b.a)
         [] IsPid(a)   -> PidRank(a.p) < PidRank(b.p)
         [] IsRef(a)   -> \/ PidRank(a.r[1]) < PidRank(b.r[1])
                          \/ a.r[1] = b.r[1] /\ a.r[2] < b.r[2]
         [] IsTuple(a) -> IF Len(a.t) # Len(b.t) THEN Len(a.t) < Len(b.t)
                          ELSE SeqLess(a.t, b.t)
         [] IsList(a)  -> SeqLess(a.l, b.l)
         [] IsMap(a)   ->
              LET ka == SortTermSet(DOMAIN a.m)
                  kb == SortTermSet(DOMAIN b.m)
              IN  IF Len(ka) # Len(kb) THEN Len(ka) < Len(kb)
                  ELSE IF ka # kb THEN SeqLess(ka, kb)
                  ELSE SeqLess([i \in 1..Len(ka) |-> a.m[ka[i]]],
                               [i \in 1..Len(kb) |-> b.m[kb[i]]])
         [] OTHER -> Assert(FALSE, "GLA_UNSUPPORTED ordering of binaries or functions")

InsertSorted(x, s) ==
  IF s = <<>> THEN <<x>>
  ELSE IF TermLess(Head(s), x) THEN <<Head(s)>> \o InsertSorted(x, Tail(s))
  ELSE <<x>> \o s
SortTerms(s) == IF s = <<>> THEN <<>> ELSE InsertSorted(Head(s), SortTerms(Tail(s)))

BifLt(a, b)  == Ok(Bool(TermLess(a, b)))
BifGt(a, b)  == Ok(Bool(TermLess(b, a)))
BifLe(a, b)  == Ok(Bool(~TermLess(b, a)))
BifGe(a, b)  == Ok(Bool(~TermLess(a, b)))
BifMax(a, b) == Ok(IF TermLess(a, b) THEN b ELSE a)
BifMin(a, b) == Ok(IF TermLess(b, a) THEN b ELSE a)

\* ---- lists -----------------------------------------------------------------
Rev(s) == [i \in 1..Len(s) |-> s[Len(s) + 1 - i]]
BadArg == Err(TAtom("badarg"))

BifAppend(a, b) ==      \* a ++ b
  IF ~IsList(a) THEN BadArg
  ELSE IF a.l = <<>> THEN Ok(b)
  ELSE IF IsList(b) THEN Ok(TList(a.l \o b.l))
  ELSE Err(TAtom("$gla_improper_list"))

RECURSIVE RemoveFirst(_, _), Subtract(_, _)
RemoveFirst(s, x) == IF s = <<>> THEN <<>>
                     ELSE IF Head(s) = x THEN Tail(s)
                     ELSE <<Head(s)>> \o RemoveFirst(Tail(s), x)
Subtract(s, u) == IF u = <<>> THEN s ELSE Subtract(RemoveFirst(s, Head(u)), Tail(u))
BifSubtract(a, b) == IF IsList(a) /\ IsList(b) THEN Ok(TList(Subtract(a.l, b.l))) ELSE BadArg

ListsReverse(a)     == IF IsList(a) THEN Ok(TList(Rev(a.l))) ELSE BadArg
ListsReverse2(a, b) == IF IsList(a) /\ IsList(b) THEN Ok(TList(Rev(a.l) \o b.l)) ELSE BadArg
ListsMember(x, a)   == IF IsList(a) THEN Ok(Bool(\E i \in 1..Len(a.l) : a.l[i] = x)) ELSE BadArg
ListsSort(a)        == IF IsList(a) THEN Ok(TList(SortTerms(a.l))) ELSE BadArg

\* ---- maps ------------------------------------------------------------------
BadMap(m) == Err(TTup(<<TAtom("badmap"), m>>))
MapKeysSeq(m)  == SortTermSet(DOMAIN m.m)
MapPairsSeq(m) == LET ks == MapKeysSeq(m)
                  IN  [i \in 1..Len(ks) |-> TTup(<<ks[i], m.m[ks[i]]>>)]
Restrict(m, S) == TMap([k \in S |-> m.m[k]])
SeqSet(s) == {s[i] : i \in 1..Len(s)}

MapsKeys(m)    == IF IsMap(m) THEN Ok(TList(MapKeysSeq(m))) ELSE BadMap(m)
MapsValues(m)  == IF IsMap(m)
                  THEN LET ks == MapKeysSeq(m) IN Ok(TList([i \in 1..Len(ks) |-> m.m[ks[i]]]))
                  ELSE BadMap(m)
MapsToList(m)  == IF IsMap(m) THEN Ok(TList(MapPairsSeq(m))) ELSE BadMap(m)
MapsRemove(k, m) == IF IsMap(m) THEN Ok(Restrict(m, DOMAIN m.m \ {k})) ELSE BadMap(m)
MapsFind(k, m) == IF ~IsMap(m) THEN BadMap(m)
                  ELSE IF HasKey(m, k) THEN Ok(TTup(<<TAtom("ok"), m.m[k]>>))
                  ELSE Ok(TAtom("error"))
MapsGet3(k, m, d) == IF ~IsMap(m) THEN BadMap(m)
                     ELSE Ok(IF HasKey(m, k) THEN m.m[k] ELSE d)
MapsMerge(a, b) == IF ~IsMap(a) THEN BadMap(a) ELSE IF ~IsMap(b) THEN BadMap(b)
                   ELSE Ok(TMap([k \in DOMAIN a.m \cup DOMAIN b.m |->
                                   IF k \in DOMAIN b.m THEN b.m[k] ELSE a.m[k]]))
MapsWith(ks, m)    == IF ~IsMap(m) THEN BadMap(m) ELSE IF ~IsList(ks) THEN BadArg
                      ELSE Ok(Restrict(m, DOMAIN m.m \cap SeqSet(ks.l)))
MapsWithout(ks, m) == IF ~IsMap(m) THEN BadMap(m) ELSE IF ~IsList(ks) THEN BadArg
                      ELSE Ok(Restrict(m, DOMAIN m.m \ SeqSet(ks.l)))
MapsNew == Ok(EmptyMap)

RECURSIVE PairsToMap(_, _)
PairsToMap(s, m) ==     \* later pairs win, as in maps:from_list/1
  IF s = <<>> THEN Ok(m)
  ELSE IF IsTup(Head(s), 2) THEN PairsToMap(Tail(s), MapPutRaw(m, Elem(Head(s), 1), Elem(Head(s), 2)))
  ELSE BadArg
MapsFromList(l) == IF IsList(l) THEN PairsToMap(l.l, EmptyMap) ELSE BadArg

\* sets version 2: a map from each element to [].
SetsNew               == Ok(EmptyMap)
SetsIsElement(x, s)   == IF IsMap(s) THEN Ok(Bool(HasKey(s, x))) ELSE BadArg
SetsAddElement(x, s)  == IF IsMap(s) THEN Ok(MapPutRaw(s, x, Nil)) ELSE BadArg
SetsDelElement(x, s)  == IF IsMap(s) THEN Ok(Restrict(s, DOMAIN s.m \ {x})) ELSE BadArg
SetsSize(s)           == IF IsMap(s) THEN Ok(TInt(Cardinality(DOMAIN s.m))) ELSE BadArg
SetsToList(s)         == IF IsMap(s) THEN Ok(TList(MapKeysSeq(s))) ELSE BadArg
SetsFromList(l)       == IF IsList(l) THEN Ok(TMap([k \in SeqSet(l.l) |-> Nil])) ELSE BadArg
SetsUnion(a, b)       == IF IsMap(a) /\ IsMap(b) THEN Ok(TMap([k \in DOMAIN a.m \cup DOMAIN b.m |-> Nil])) ELSE BadArg
SetsSubtract(a, b)    == IF IsMap(a) /\ IsMap(b) THEN Ok(Restrict(a, DOMAIN a.m \ DOMAIN b.m)) ELSE BadArg
SetsIntersection(a, b) == IF IsMap(a) /\ IsMap(b) THEN Ok(Restrict(a, DOMAIN a.m \cap DOMAIN b.m)) ELSE BadArg
SetsIsSubset(a, b)    == IF IsMap(a) /\ IsMap(b) THEN Ok(Bool(DOMAIN a.m \subseteq DOMAIN b.m)) ELSE BadArg

\* ---- enumerables -----------------------------------------------------------
\* Lists in their own order. Maps and MapSets in key order: that is what the
\* BEAM does for maps of up to 32 keys whose keys are not atoms; it is not a
\* language guarantee, and the manifest records it as an assumption.
IsStruct(x, name) == IsMap(x) /\ HasKey(x, TAtom("__struct__"))
                     /\ MapGet(x, TAtom("__struct__")) = TAtom(name)
NotEnumerable == Err(TTup(<<TAtom("$gla_unsupported"), TInt(0)>>))
ToSeq(x) ==
  IF IsList(x) THEN Ok(x.l)
  ELSE IF IsStruct(x, "Elixir.MapSet") THEN Ok(MapKeysSeq(MapGet(x, TAtom("map"))))
  ELSE IF IsMap(x) /\ ~HasKey(x, TAtom("__struct__")) THEN Ok(MapPairsSeq(x))
  ELSE NotEnumerable

Truthy(v) == v # False /\ v # TAtom("nil")

RECURSIVE FoldSeq(_, _, _, _, _), FoldWhile(_, _, _, _, _), MapSeq(_, _, _, _, _),
          FindSeq(_, _, _, _, _), FilterSeq(_, _, _, _, _), FoldMap(_, _, _, _, _, _),
          MergeWith(_, _, _, _, _, _), AllSeq(_, _, _, _), AnySeq(_, _, _, _)

\* Each of these calls a closure, which may change the heap h, so the heap is
\* passed along and returned: OkH(value, heap) or Err(reason).

FoldSeq(self, s, acc, f, h) ==          \* f.(element, acc)
  IF s = <<>> THEN OkH(acc, h)
  ELSE LET r == ApplyFun(self, f, <<Head(s), acc>>, h)
       IN  IF r.ok THEN FoldSeq(self, Tail(s), r.v, f, r.h) ELSE r

FoldWhile(self, s, acc, f, h) ==        \* f returns {:cont, acc} or {:halt, acc}
  IF s = <<>> THEN OkH(acc, h)
  ELSE LET r == ApplyFun(self, f, <<Head(s), acc>>, h)
       IN  IF ~r.ok THEN r
           ELSE IF IsTup(r.v, 2) /\ Elem(r.v, 1) = TAtom("cont")
           THEN FoldWhile(self, Tail(s), Elem(r.v, 2), f, r.h)
           ELSE IF IsTup(r.v, 2) /\ Elem(r.v, 1) = TAtom("halt") THEN OkH(Elem(r.v, 2), r.h)
           ELSE Err(TAtom("case_clause"))

MapSeq(self, s, f, done, h) ==
  IF s = <<>> THEN OkH(TList(done), h)
  ELSE LET r == ApplyFun(self, f, <<Head(s)>>, h)
       IN  IF r.ok THEN MapSeq(self, Tail(s), f, Append(done, r.v), r.h) ELSE r

FilterSeq(self, s, f, done, h) ==
  IF s = <<>> THEN OkH(TList(done), h)
  ELSE LET r == ApplyFun(self, f, <<Head(s)>>, h)
       IN  IF ~r.ok THEN r
           ELSE FilterSeq(self, Tail(s), f,
                          IF Truthy(r.v) THEN Append(done, Head(s)) ELSE done, r.h)

FindSeq(self, s, default, f, h) ==
  IF s = <<>> THEN OkH(default, h)
  ELSE LET r == ApplyFun(self, f, <<Head(s)>>, h)
       IN  IF ~r.ok THEN r
           ELSE IF Truthy(r.v) THEN OkH(Head(s), r.h)
           ELSE FindSeq(self, Tail(s), default, f, r.h)

AllSeq(self, s, f, h) ==
  IF s = <<>> THEN OkH(True, h)
  ELSE LET r == ApplyFun(self, f, <<Head(s)>>, h)
       IN  IF ~r.ok THEN r
           ELSE IF Truthy(r.v) THEN AllSeq(self, Tail(s), f, r.h) ELSE OkH(False, r.h)

AnySeq(self, s, f, h) ==
  IF s = <<>> THEN OkH(False, h)
  ELSE LET r == ApplyFun(self, f, <<Head(s)>>, h)
       IN  IF ~r.ok THEN r
           ELSE IF Truthy(r.v) THEN OkH(True, r.h) ELSE AnySeq(self, Tail(s), f, r.h)

\* maps:fold/3: f.(key, value, acc), over keys in order
FoldMap(self, ks, m, acc, f, h) ==
  IF ks = <<>> THEN OkH(acc, h)
  ELSE LET r == ApplyFun(self, f, <<Head(ks), m.m[Head(ks)], acc>>, h)
       IN  IF r.ok THEN FoldMap(self, Tail(ks), m, r.v, f, r.h) ELSE r

\* maps:merge_with/3: f.(key, value1, value2) for keys in both
MergeWith(self, ks, a, acc, f, h) ==
  IF ks = <<>> THEN OkH(acc, h)
  ELSE LET k == Head(ks)
       IN  IF ~HasKey(a, k) THEN MergeWith(self, Tail(ks), a, acc, f, h)
           ELSE LET r == ApplyFun(self, f, <<k, a.m[k], acc.m[k]>>, h)
                IN  IF r.ok THEN MergeWith(self, Tail(ks), a, MapPutRaw(acc, k, r.v), f, r.h)
                    ELSE r

WithSeq(x, Op(_)) == LET s == ToSeq(x) IN IF s.ok THEN Op(s.v) ELSE s

EnumReduce(self, en, acc, f, h)      == WithSeq(en, LAMBDA s : FoldSeq(self, s, acc, f, h))
EnumReduceWhile(self, en, acc, f, h) == WithSeq(en, LAMBDA s : FoldWhile(self, s, acc, f, h))
EnumMap(self, en, f, h)              == WithSeq(en, LAMBDA s : MapSeq(self, s, f, <<>>, h))
EnumFilter(self, en, f, h)           == WithSeq(en, LAMBDA s : FilterSeq(self, s, f, <<>>, h))
EnumFind(self, en, f, h)             == WithSeq(en, LAMBDA s : FindSeq(self, s, TAtom("nil"), f, h))
EnumAll(self, en, f, h)              == WithSeq(en, LAMBDA s : AllSeq(self, s, f, h))
EnumAny(self, en, f, h)              == WithSeq(en, LAMBDA s : AnySeq(self, s, f, h))
EnumEach(self, en, f, h) ==
  WithSeq(en, LAMBDA s : LET r == MapSeq(self, s, f, <<>>, h)
                         IN  IF r.ok THEN OkH(TAtom("ok"), r.h) ELSE r)
EnumCount(en)   == WithSeq(en, LAMBDA s : Ok(TInt(Len(s))))
EnumToList(en)  == WithSeq(en, LAMBDA s : Ok(TList(s)))
EnumReverse(en) == WithSeq(en, LAMBDA s : Ok(TList(Rev(s))))
EnumSort(en)    == WithSeq(en, LAMBDA s : Ok(TList(SortTerms(s))))
EnumMember(en, x) == WithSeq(en, LAMBDA s : Ok(Bool(\E i \in 1..Len(s) : s[i] = x)))
EnumEmpty(en)   == WithSeq(en, LAMBDA s : Ok(Bool(s = <<>>)))

ListsFoldl(self, f, acc, l, h) == IF IsList(l) THEN FoldSeq(self, l.l, acc, f, h) ELSE BadArg
ListsMap(self, f, l, h)        == IF IsList(l) THEN MapSeq(self, l.l, f, <<>>, h) ELSE BadArg
ListsFilter(self, f, l, h)     == IF IsList(l) THEN FilterSeq(self, l.l, f, <<>>, h) ELSE BadArg
MapsFold(self, f, acc, m, h)   == IF IsMap(m) THEN FoldMap(self, MapKeysSeq(m), m, acc, f, h)
                                  ELSE BadMap(m)
MapsMergeWith(self, f, a, b, h) ==
  IF ~IsMap(a) THEN BadMap(a) ELSE IF ~IsMap(b) THEN BadMap(b)
  ELSE LET both == MapsMerge(a, b) IN MergeWith(self, MapKeysSeq(b), a, both.v, f, h)
\* ===========================================================================

\* map.field on something whose shape the compiler could not see
NoParensRemote(x, key) ==
  IF IsMap(x) THEN Ok(TTup(<<TAtom("error"), TTup(<<TAtom("badkey"), key, x>>)>>))
  ELSE IF IsAtom(x) /\ ~IsBool(x) /\ x # TAtom("nil") THEN NotEnumerable   \* Mod.fun without ()
  ELSE Ok(TTup(<<TAtom("error"), TTup(<<TAtom("badmap"), x>>)>>))
