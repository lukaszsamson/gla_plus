\* ===========================================================================
\* GlaLib: pasted into every generated GlaCode module. It needs three
\* generated definitions that come before it:
\*   AtomRank(s)   position of an atom in Erlang's atom order
\*   AtomBytes(s), AtomInsp(s)  the name of an atom and how inspect prints
\*                 it, as bytes; BytesAtom(bs) the atom with that name
\*   PidRank(p)    an order on the scenario's processes
\*   ApplyFun(self, f, args, h)   calls a closure; declared RECURSIVE above
\* ===========================================================================

\* ---- Erlang term order ----------------------------------------------------
\* number < atom < reference < fun < pid < tuple < map < list < bitstring
\* binaries compare byte by byte, a prefix before what it is a prefix of
RECURSIVE BytesLess(_, _)
BytesLess(a, b) == IF b = <<>> THEN FALSE
                   ELSE IF a = <<>> THEN TRUE
                   ELSE IF Head(a) # Head(b) THEN Head(a) < Head(b)
                   ELSE BytesLess(Tail(a), Tail(b))
RECURSIVE Less(_, _, _), SeqLess(_, _, _), SortTermSet(_)
RECURSIVE ConsLess(_, _, _, _, _)

\* An unnamed table id is a reference on the BEAM; here it sorts after the
\* references the process made, by owner and then by age.
TypeRank(x) == CASE IsInt(x) -> 1 [] IsFlt(x) -> 1 [] IsAtom(x) -> 2 [] IsRef(x) -> 3 [] Is(x, "e") -> 3
                 [] IsFun(x) -> 4
                 [] IsPid(x) -> 6 [] IsTuple(x) -> 7 [] IsMap(x) -> 8 [] IsList(x) -> 9
                 [] IsImp(x) -> 9
                 [] OTHER -> 10

SeqLess(s, u, gla_exact) ==
  IF s = <<>> THEN u # <<>>
  ELSE IF u = <<>> THEN FALSE
  ELSE IF Head(s) = Head(u) THEN SeqLess(Tail(s), Tail(u), gla_exact)
  ELSE IF Less(Head(s), Head(u), gla_exact) THEN TRUE
  \* (1 and 1.0: neither is less, the next elements decide)
  ELSE IF Less(Head(u), Head(s), gla_exact) THEN FALSE
  ELSE SeqLess(Tail(s), Tail(u), gla_exact)

\* Merge sort, for more than a few terms: gla_s sorted, from i to j.
RECURSIVE GlaSetSeq(_, _), GlaMerge(_, _, _, _, _, _), GlaMergeSort(_, _, _, _)
GlaSetSeq(S, gla_done) ==
  IF S = {} THEN gla_done
  ELSE LET x == CHOOSE x \in S : TRUE IN GlaSetSeq(S \ {x}, Append(gla_done, x))
GlaMerge(a, i, b, j, gla_done, gla_exact) ==
  IF i > Len(a) THEN gla_done \o SubSeq(b, j, Len(b))
  ELSE IF j > Len(b) THEN gla_done \o SubSeq(a, i, Len(a))
  ELSE IF Less(b[j], a[i], gla_exact) THEN GlaMerge(a, i, b, j + 1, Append(gla_done, b[j]), gla_exact)
  ELSE GlaMerge(a, i + 1, b, j, Append(gla_done, a[i]), gla_exact)
GlaMergeSort(gla_s, i, j, gla_exact) ==
  IF i = j THEN <<gla_s[i]>>
  ELSE LET m == (i + j) \div 2
       IN  GlaMerge(GlaMergeSort(gla_s, i, m, gla_exact), 1,
                    GlaMergeSort(gla_s, m + 1, j, gla_exact), 1, <<>>, gla_exact)

SortTermSet(S) ==
  IF S = {} THEN <<>>
  ELSE IF Cardinality(S) > 8 THEN GlaMergeSort(GlaSetSeq(S, <<>>), 1, Cardinality(S), TRUE)
  ELSE LET gla_least == CHOOSE x \in S : \A y \in S : x = y \/ Less(x, y, TRUE)
       IN  <<gla_least>> \o SortTermSet(S \ {gla_least})

Less(a, b, gla_exact) ==
  IF TypeRank(a) # TypeRank(b) THEN TypeRank(a) < TypeRank(b)
  ELSE IF gla_exact /\ IsNum(a) /\ IsInt(a) # IsInt(b) THEN IsInt(a)
  ELSE CASE IsInt(a) /\ IsInt(b) -> a.i < b.i
         [] IsNum(a)   -> NumN(a) * NumD(b) < NumN(b) * NumD(a)
         [] IsAtom(a)  -> AtomRank(a.a) < AtomRank(b.a)
         [] IsPid(a)   -> PidRank(a.p) < PidRank(b.p)
         [] IsRef(a) /\ IsRef(b) -> \/ PidRank(a.r[1]) < PidRank(b.r[1])
                                    \/ a.r[1] = b.r[1] /\ a.r[2] < b.r[2]
         [] IsRef(a) /\ Is(b, "e") -> TRUE
         [] Is(a, "e") /\ IsRef(b) -> FALSE
         [] Is(a, "e") /\ Is(b, "e") -> \/ PidRank(a.e[1]) < PidRank(b.e[1])
                                        \/ a.e[1] = b.e[1] /\ a.e[2] < b.e[2]
         [] IsTuple(a) -> IF Len(a.t) # Len(b.t) THEN Len(a.t) < Len(b.t)
                          ELSE SeqLess(a.t, b.t, gla_exact)
         [] IsList(a) /\ IsList(b) -> SeqLess(a.l, b.l, gla_exact)
         \* (one of the two is an improper list: cell by cell)
         [] IsList(a) \/ IsImp(a) ->
              ConsLess(IF IsImp(a) THEN a.il ELSE a.l, IF IsImp(a) THEN a.it ELSE Nil,
                       IF IsImp(b) THEN b.il ELSE b.l, IF IsImp(b) THEN b.it ELSE Nil, gla_exact)
         [] IsMap(a)   ->
              LET gla_ka == SortTermSet(DOMAIN a.m)
                  gla_kb == SortTermSet(DOMAIN b.m)
              IN  IF Len(gla_ka) # Len(gla_kb) THEN Len(gla_ka) < Len(gla_kb)
                  ELSE IF gla_ka # gla_kb THEN SeqLess(gla_ka, gla_kb, TRUE)
                  ELSE SeqLess([i \in 1..Len(gla_ka) |-> a.m[gla_ka[i]]],
                               [i \in 1..Len(gla_kb) |-> b.m[gla_kb[i]]], gla_exact)
         [] Is(a, "b") -> BytesLess(a.b, b.b)
         [] OTHER -> Assert(FALSE, "GLA_UNSUPPORTED ordering of functions")

\* Lists as cons cells: heads in order, then what is left of each.
ConsLess(gla_sa, ta, gla_sb, gla_tb, gla_exact) ==
  LET rest(s, t) == IF s = <<>> THEN t ELSE IF t = Nil THEN TList(s) ELSE TImp(s, t)
  IN  \* ([] against a cell: [] is less.  Less would come back here with
      \* the same arguments when the cell belongs to an improper list.)
      IF gla_sa = <<>> /\ ta = Nil /\ gla_sb # <<>> THEN TRUE
      ELSE IF gla_sb = <<>> /\ gla_tb = Nil /\ gla_sa # <<>> THEN FALSE
      ELSE IF gla_sa = <<>> \/ gla_sb = <<>>
      THEN rest(gla_sa, ta) # rest(gla_sb, gla_tb) /\ Less(rest(gla_sa, ta), rest(gla_sb, gla_tb), gla_exact)
      ELSE IF Less(Head(gla_sa), Head(gla_sb), gla_exact) THEN TRUE
      ELSE IF Less(Head(gla_sb), Head(gla_sa), gla_exact) THEN FALSE
      ELSE ConsLess(Tail(gla_sa), ta, Tail(gla_sb), gla_tb, gla_exact)

TermLess(a, b) == Less(a, b, FALSE)

\* Lists use numeric order. Equal terms (including 1 and 1.0) keep
\* their input order because the merge takes the left element on ties.
SortTerms(s) == IF Len(s) < 2 THEN s ELSE GlaMergeSort(s, 1, Len(s), FALSE)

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
  ELSE IF IsImp(b) THEN Ok(TImp(a.l \o b.il, b.it))
  ELSE Ok(TImp(a.l, b))

RECURSIVE RemoveFirst(_, _), Subtract(_, _)
RemoveFirst(s, x) == IF s = <<>> THEN <<>>
                     ELSE IF Head(s) = x THEN Tail(s)
                     ELSE <<Head(s)>> \o RemoveFirst(Tail(s), x)
Subtract(s, u) == IF u = <<>> THEN s ELSE Subtract(RemoveFirst(s, Head(u)), Tail(u))
BifSubtract(a, b) == IF IsList(a) /\ IsList(b) THEN Ok(TList(Subtract(a.l, b.l))) ELSE BadArg

\* (reverse/1 is Erlang code that hands a longer list to the BIF reverse/2)
ListsReverse(a)     == IF IsList(a) THEN Ok(TList(Rev(a.l)))
                       ELSE IF IsImp(a) /\ Len(a.il) >= 2 THEN BadArg
                       ELSE Err(TAtom("function_clause"))
\* reverse/2: the tail is any term
ListsReverse2(a, b) == IF ~IsList(a) THEN BadArg
                       ELSE IF IsList(b) THEN Ok(TList(Rev(a.l) \o b.l))
                       ELSE IF a.l = <<>> THEN Ok(b)
                       ELSE IF IsImp(b) THEN Ok(TImp(Rev(a.l) \o b.il, b.it))
                       ELSE Ok(TImp(Rev(a.l), b))
\* member/2, keyfind/3, keymember/3 are BIFs that stop where they find
\* it: an improper list is badarg only when they reach its end
ListsMember(x, a)   == IF IsList(a) THEN Ok(Bool(\E i \in 1..Len(a.l) : a.l[i] = x))
                       ELSE IF IsImp(a) /\ (\E i \in 1..Len(a.il) : a.il[i] = x) THEN Ok(True)
                       ELSE BadArg
\* keyfind / keymember / keydelete: tuples whose n-th element equals the
\* key (as == does: 1 and 1.0 are equal)
KeyHits(k, n, l) == {i \in 1..Len(l) : IsTuple(l[i]) /\ Len(l[i].t) >= n /\ TermEqv(l[i].t[n], k)}
KeyArgs(n, a) == IsInt(n) /\ n.i >= 1 /\ IsList(a)
ListsKeyfind(k, n, a) ==
  IF IsInt(n) /\ n.i >= 1 /\ IsImp(a) /\ KeyHits(k, n.i, a.il) # {}
  THEN LET hits == KeyHits(k, n.i, a.il)
       IN  Ok(a.il[CHOOSE i \in hits : \A j \in hits : i <= j])
  ELSE IF ~KeyArgs(n, a) THEN BadArg
  ELSE LET hits == KeyHits(k, n.i, a.l)
       IN  Ok(IF hits = {} THEN False ELSE a.l[CHOOSE i \in hits : \A j \in hits : i <= j])
ListsKeymember(k, n, a) ==
  IF IsInt(n) /\ n.i >= 1 /\ IsImp(a) /\ KeyHits(k, n.i, a.il) # {} THEN Ok(True)
  ELSE IF ~KeyArgs(n, a) THEN BadArg ELSE Ok(Bool(KeyHits(k, n.i, a.l) # {}))
\* (keydelete/3, sort/1, duplicate/2 and the functions of sets are Erlang
\* code: what they do not take is a function_clause)
ListsKeydelete(k, n, a) ==
  IF IsImp(a) /\ IsInt(n) /\ n.i >= 1
  THEN LET hits == KeyHits(k, n.i, a.il)
       IN IF hits = {} THEN Err(TAtom("function_clause"))
          ELSE LET gla_first == CHOOSE i \in hits : \A j \in hits : i <= j
                   rest == SubSeq(a.il, 1, gla_first - 1) \o SubSeq(a.il, gla_first + 1, Len(a.il))
               IN Ok(IF rest = <<>> THEN a.it ELSE TImp(rest, a.it))
  ELSE IF ~KeyArgs(n, a) THEN Err(TAtom("function_clause"))
  ELSE LET hits == KeyHits(k, n.i, a.l)
       IN  IF hits = {} THEN Ok(a)
           ELSE LET gla_first == CHOOSE i \in hits : \A j \in hits : i <= j
                IN  Ok(TList(SubSeq(a.l, 1, gla_first - 1) \o SubSeq(a.l, gla_first + 1, Len(a.l))))
ListsSort(a)        == IF IsList(a) THEN Ok(TList(SortTerms(a.l))) ELSE Err(TAtom("function_clause"))

\* ---- maps ------------------------------------------------------------------
BadMap(m) == Err(TTup(<<TAtom("badmap"), m>>))
IntKeyRank(k) == IF k.i >= GlaIntKeyBase /\ k.i <= GlaIntKeyBase + (Len(GlaIntKeyRanks) - 1)
                 THEN GlaIntKeyRanks[k.i - GlaIntKeyBase + 1]
                 ELSE GlaOtherIntRank(k.i)
RECURSIVE HashKeys(_)
HashKeys(S) == IF S = {} THEN <<>>
               ELSE LET k == CHOOSE x \in S : \A y \in S : IntKeyRank(x) <= IntKeyRank(y)
                    IN <<k>> \o HashKeys(S \ {k})
MapKeysSeq(m) == LET S == DOMAIN m.m
                 IN IF Cardinality(S) > 32 /\ (\A k \in S : IsInt(k))
                    THEN HashKeys(S) ELSE SortTermSet(S)

\* to_string, atoms and inspect
StrOf(x) == IF Is(x, "b") THEN Ok(x)
            ELSE IF x = TAtom("nil") THEN Ok(TBin(<<>>))
            ELSE IF Is(x, "a") THEN Ok(TBin(AtomBytes(x.a)))
            ELSE IF Is(x, "i") THEN Ok(TBin(IntBytes(x.i)))
            ELSE Err(Unsupported(-3))
AtomToBin(x) == IF Is(x, "a") THEN Ok(TBin(AtomBytes(x.a))) ELSE Err(TAtom("badarg"))
\* atom_to_list/1, list_to_atom/1, list_to_existing_atom/1 (characters
\* below 128: the name's bytes are its characters)
AtomToList(x) == IF ~Is(x, "a") THEN Err(TAtom("badarg"))
                 ELSE IF ~Ascii(AtomBytes(x.a)) THEN StrUnsup
                 ELSE Ok(TList([i \in 1..Len(AtomBytes(x.a)) |-> TInt(AtomBytes(x.a)[i])]))
ListToAtom(x) == IF ~IsChars(x) THEN Err(TAtom("badarg"))
                 ELSE IF ~Ascii(CharBytes(x)) THEN StrUnsup
                 ELSE Ok(TAtom(BytesAtom(CharBytes(x))))
ListToExistingAtom(x) == IF ~IsChars(x) THEN Err(TAtom("badarg"))
                         ELSE IF ~Ascii(CharBytes(x)) THEN StrUnsup
                         ELSE IF IsAtomName(CharBytes(x)) THEN Ok(TAtom(BytesAtom(CharBytes(x))))
                         ELSE Err(Unsupported(-14))
BinToAtom(x) == IF Is(x, "b") THEN Ok(TAtom(BytesAtom(x.b))) ELSE Err(TAtom("badarg"))
\* to_existing_atom: the atoms the model knows of are the ones the program
\* contains. The BEAM has many more (OTP's, Elixir's, the dependencies'),
\* so for another name the model cannot say whether the atom exists.
BinToExistingAtom(x) == IF ~Is(x, "b") THEN Err(TAtom("badarg"))
                        ELSE IF IsAtomName(x.b) THEN Ok(TAtom(BytesAtom(x.b)))
                        ELSE Err(Unsupported(-14))
\* with an encoding given: utf8 as above, latin1 the same for ASCII names
EncOk(gla_enc) == gla_enc \in {TAtom("utf8"), TAtom("unicode"), TAtom("latin1")}
AtomToBinEnc(x, gla_enc) == IF ~Is(x, "a") \/ ~EncOk(gla_enc) THEN Err(TAtom("badarg"))
                        ELSE IF gla_enc = TAtom("latin1") /\ ~Ascii(AtomBytes(x.a)) THEN StrUnsup
                        ELSE AtomToBin(x)
BinToAtomEnc(x, gla_enc) == IF ~Is(x, "b") \/ ~EncOk(gla_enc) THEN Err(TAtom("badarg"))
                        ELSE IF gla_enc = TAtom("latin1") /\ ~Ascii(x.b) THEN StrUnsup
                        ELSE BinToAtom(x)
BinToExistingAtomEnc(x, gla_enc) == IF ~Is(x, "b") \/ ~EncOk(gla_enc) THEN Err(TAtom("badarg"))
                                ELSE IF gla_enc = TAtom("latin1") /\ ~Ascii(x.b) THEN StrUnsup
                                ELSE BinToExistingAtom(x)
\* inspect: as Elixir prints integers, atoms, strings, tuples, lists and
\* maps (keys in term order); pids, references and functions by their
\* names in the model
RECURSIVE InspBytes(_), InspSeq(_), InspPairs(_, _), InspKw(_), InspKwMap(_, _), EscBytes(_),
          InspOk(_), InspInts(_)
\* a byte inside "..." or ~c"...": the escapes Elixir writes
EscByte(c) == CASE c = 34 -> <<92, 34>> [] c = 92 -> <<92, 92>> [] c = 10 -> <<92, 110>>
                [] c = 9 -> <<92, 116>> [] c = 13 -> <<92, 114>> [] c = 7 -> <<92, 97>>
                [] c = 8 -> <<92, 98>> [] c = 11 -> <<92, 118>> [] c = 12 -> <<92, 102>>
                [] c = 27 -> <<92, 101>> [] c = 127 -> <<92, 100>> [] OTHER -> <<c>>
\* (the two characters that would start an interpolation: \#{ )
EscBytes(s) == IF s = <<>> THEN <<>>
               ELSE IF Len(s) >= 2 /\ s[1] = 35 /\ s[2] = 123
               THEN <<92, 35, 123>> \o EscBytes(Tail(Tail(s)))
               ELSE EscByte(Head(s)) \o EscBytes(Tail(s))
\* a list of printable characters is written ~c"..." (DEL is printable in
\* a string and not in a charlist)
InspChar(c) == Is(c, "i") /\ (c.i \in 32..126 \/ c.i \in {7, 8, 9, 10, 11, 12, 13, 27})
\* a binary that is printable text is written "..."; another <<1, 2>>
InspText(b) == \A i \in 1..Len(b) : b[i] \in 32..127 \/ b[i] \in {7, 8, 9, 10, 11, 12, 13, 27}
InspInts(b) == IF b = <<>> THEN <<>>
               ELSE IntBytes(Head(b)) \o (IF Len(b) = 1 THEN <<>> ELSE <<44, 32>> \o InspInts(Tail(b)))
\* What inspect is modelled for: not a float (its shortest decimal form),
\* not an improper list, not text outside ASCII (printable or not is a
\* question of Unicode), not a struct (its Inspect protocol, or #Name<...>).
InspOk(x) ==
  CASE Is(x, "b") -> Ascii(x.b)
    [] IsTuple(x) -> \A i \in 1..Len(x.t) : InspOk(x.t[i])
    [] IsList(x)  -> \A i \in 1..Len(x.l) : InspOk(x.l[i])
    [] IsMap(x)   -> TAtom("__struct__") \notin DOMAIN x.m /\ \A k \in DOMAIN x.m : InspOk(k) /\ InspOk(x.m[k])
    [] IsImp(x)   -> FALSE
    [] IsFlt(x)   -> FALSE
    [] OTHER      -> TRUE
InspCharlist(l) == l # <<>> /\ \A i \in 1..Len(l) : InspChar(l[i])
\* an atom that is written `name: value` as a key (not an alias, not quoted)
\* (a name that needs quotes is written "the name": value)
InspKey(a) == Is(a, "a") /\
              (a \in {TAtom("nil"), TAtom("true"), TAtom("false")} \/
               LET s == AtomInsp(a.a) IN s[1] = 58)
InspKeyBytes(a) == LET s == AtomInsp(a.a) IN (IF s[1] = 58 THEN Tail(s) ELSE s) \o <<58, 32>>
InspKwList(l) == l # <<>> /\ \A i \in 1..Len(l) : IsTuple(l[i]) /\ Len(l[i].t) = 2 /\ InspKey(l[i].t[1])
InspSeq(s) == IF s = <<>> THEN <<>>
              ELSE InspBytes(Head(s)) \o (IF Len(s) = 1 THEN <<>> ELSE <<44, 32>> \o InspSeq(Tail(s)))
InspKw(s) == IF s = <<>> THEN <<>>
             ELSE InspKeyBytes(Head(s).t[1]) \o InspBytes(Head(s).t[2])
                  \o (IF Len(s) = 1 THEN <<>> ELSE <<44, 32>> \o InspKw(Tail(s)))
InspKwMap(m, ks) ==
  IF ks = <<>> THEN <<>>
  ELSE InspKeyBytes(Head(ks)) \o InspBytes(m.m[Head(ks)])
       \o (IF Len(ks) = 1 THEN <<>> ELSE <<44, 32>> \o InspKwMap(m, Tail(ks)))
InspPairs(m, ks) ==
  IF ks = <<>> THEN <<>>
  ELSE InspBytes(Head(ks)) \o <<32, 61, 62, 32>> \o InspBytes(m.m[Head(ks)])
       \o (IF Len(ks) = 1 THEN <<>> ELSE <<44, 32>> \o InspPairs(m, Tail(ks)))
InspBytes(x) ==
  CASE Is(x, "i") -> IntBytes(x.i)
    [] Is(x, "a") -> AtomInsp(x.a)
    [] Is(x, "b") -> IF InspText(x.b) THEN <<34>> \o EscBytes(x.b) \o <<34>>
                     ELSE <<60, 60>> \o InspInts(x.b) \o <<62, 62>>
    [] IsTuple(x) -> <<123>> \o InspSeq(x.t) \o <<125>>
    [] IsList(x)  -> IF InspCharlist(x.l)
                     THEN <<126, 99, 34>> \o EscBytes([i \in 1..Len(x.l) |-> x.l[i].i]) \o <<34>>
                     ELSE IF InspKwList(x.l) THEN <<91>> \o InspKw(x.l) \o <<93>>
                     ELSE <<91>> \o InspSeq(x.l) \o <<93>>
    [] IsMap(x)   -> IF DOMAIN x.m # {} /\ \A k \in DOMAIN x.m : InspKey(k)
                     THEN <<37, 123>> \o InspKwMap(x, MapKeysSeq(x)) \o <<125>>
                     ELSE <<37, 123>> \o InspPairs(x, MapKeysSeq(x)) \o <<125>>
    [] IsPid(x)   -> <<35, 80, 73, 68, 60>> \o IntBytes(PidRank(PidOf(x))) \o <<62>>
    [] IsRef(x)   -> <<35, 82, 101, 102, 60>> \o IntBytes(PidRank(RefOf(x)[1])) \o <<46>>
                     \o IntBytes(RefOf(x)[2]) \o <<62>>
    [] OTHER      -> <<35, 70, 117, 110, 99, 116, 105, 111, 110, 60, 62>>
Inspect(x) == IF InspOk(x) THEN Ok(TBin(InspBytes(x))) ELSE Err(Unsupported(-13))
InspectOpts(x, o) ==
  IF Is(o, "l") /\ \A i \in 1..Len(o.l) :
       /\ IsTup(o.l[i], 2) /\ o.l[i].t[2] = TAtom("infinity")
       /\ o.l[i].t[1] \in {TAtom("limit"), TAtom("printable_limit")}
  THEN Inspect(x) ELSE Err(Unsupported(-17))
MapPairsSeq(m) == LET ks == MapKeysSeq(m)
                  IN  [i \in 1..Len(ks) |-> TTup(<<ks[i], m.m[ks[i]]>>)]
Restrict(m, S) == TMap([k \in S |-> m.m[k]])
SeqSet(s) == {s[i] : i \in 1..Len(s)}

MapsKeys(m)    == IF IsMap(m) THEN Ok(TList(MapKeysSeq(m))) ELSE BadMap(m)
MapsValues(m)  == IF IsMap(m)
                  THEN LET ks == MapKeysSeq(m) IN Ok(TList([i \in 1..Len(ks) |-> m.m[ks[i]]]))
                  ELSE BadMap(m)
\* A map iterator is an improper list with the map as its tail. Keep the
\* remaining keys there, so map consumers can resume from maps:next/1.
MapIt(ks, m) == TImp(<<TList(ks)>>, m)
IsMapIt(gla_it) == IsImp(gla_it) /\ Len(gla_it.il) = 1 /\ IsMap(gla_it.it)
               /\ (gla_it.il[1] = TInt(0) \/ (IsList(gla_it.il[1]) /\ \A k \in SeqSet(gla_it.il[1].l) : HasKey(gla_it.it, k)))
ItKeys(gla_it) == IF IsList(gla_it.il[1]) THEN gla_it.il[1].l ELSE MapKeysSeq(gla_it.it)
MapsIterator(m) == IF IsMap(m) THEN Ok(TImp(<<TInt(0)>>, m)) ELSE BadMap(m)
MapsIteratorOrder(m, gla_order) ==
  IF ~IsMap(m) THEN BadMap(m)
  ELSE IF gla_order = TAtom("undefined") THEN MapsIterator(m)
  ELSE IF gla_order = TAtom("ordered") THEN Ok(MapIt(SortTermSet(DOMAIN m.m), m))
  ELSE IF gla_order = TAtom("reversed") THEN Ok(MapIt(Rev(SortTermSet(DOMAIN m.m)), m))
  ELSE IF IsFun(gla_order) /\ gla_order.f[2] = 2 THEN Err(Unsupported(-19)) ELSE BadArg
RECURSIVE ItChain(_, _), MapsToList(_)
ItChain(ks, m) == IF ks = <<>> THEN TAtom("none")
                  ELSE TTup(<<Head(ks), m.m[Head(ks)], ItChain(Tail(ks), m)>>)
MapsToList(m) == IF IsMap(m) THEN Ok(TList(MapPairsSeq(m)))
                 ELSE IF IsMapIt(m) THEN LET ks == ItKeys(m) IN
                   Ok(TList([i \in 1..Len(ks) |-> TTup(<<ks[i], m.it.m[ks[i]]>>)]))
                 ELSE IF IsTup(m, 3) THEN LET r == MapsToList(Elem(m, 3)) IN
                   IF r.ok THEN Ok(TList(<<TTup(<<Elem(m, 1), Elem(m, 2)>>)>> \o r.v.l)) ELSE r
                 ELSE IF m = TAtom("none") THEN Ok(Nil) ELSE BadMap(m)
MapsNext(gla_it) == IF gla_it = TAtom("none") \/ IsTup(gla_it, 3) THEN Ok(gla_it)
                ELSE IF IsMapIt(gla_it) THEN Ok(ItChain(ItKeys(gla_it), gla_it.it)) ELSE BadArg
MapsRemove(k, m) == IF IsMap(m) THEN Ok(Restrict(m, DOMAIN m.m \ {k})) ELSE BadMap(m)
MapsTake(k, m) == IF ~IsMap(m) THEN BadMap(m)
                  ELSE IF HasKey(m, k)
                  THEN Ok(TTup(<<m.m[k], Restrict(m, DOMAIN m.m \ {k})>>))
                  ELSE Ok(TAtom("error"))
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
MapsFromKeys(l, v) == IF IsList(l) THEN Ok(TMap([k \in SeqSet(l.l) |-> v])) ELSE BadArg

\* sets version 2: a map from each element to [].
SetsNew               == Ok(EmptyMap)
SetsIsElement(x, s)   == IF IsMap(s) THEN Ok(Bool(HasKey(s, x))) ELSE Err(TAtom("function_clause"))
SetsAddElement(x, s)  == IF IsMap(s) THEN Ok(MapPutRaw(s, x, Nil)) ELSE Err(TAtom("function_clause"))
SetsDelElement(x, s)  == IF IsMap(s) THEN Ok(Restrict(s, DOMAIN s.m \ {x})) ELSE Err(TAtom("function_clause"))
SetsSize(s)           == IF IsMap(s) THEN Ok(TInt(Cardinality(DOMAIN s.m))) ELSE Err(TAtom("function_clause"))
SetsToList(s)         == IF IsMap(s) THEN Ok(TList(MapKeysSeq(s))) ELSE Err(TAtom("function_clause"))
SetsFromList(l)       == IF IsList(l) THEN Ok(TMap([k \in SeqSet(l.l) |-> Nil])) ELSE BadArg
SetsUnion(a, b)       == IF IsMap(a) /\ IsMap(b) THEN Ok(TMap([k \in DOMAIN a.m \cup DOMAIN b.m |-> Nil])) ELSE Err(TAtom("function_clause"))
SetsSubtract(a, b)    == IF IsMap(a) /\ IsMap(b) THEN Ok(Restrict(a, DOMAIN a.m \ DOMAIN b.m)) ELSE Err(TAtom("function_clause"))
SetsIntersection(a, b) == IF IsMap(a) /\ IsMap(b) THEN Ok(Restrict(a, DOMAIN a.m \cap DOMAIN b.m)) ELSE Err(TAtom("function_clause"))
SetsIsSubset(a, b)    == IF IsMap(a) /\ IsMap(b) THEN Ok(Bool(DOMAIN a.m \subseteq DOMAIN b.m)) ELSE Err(TAtom("function_clause"))

\* whereis: a name is registered while its process is alive.
\* (h.reg: the names given during the run, which come first)
\* {:via, Registry, {registry, key}} (or {registry, key, value}): the
\* process that has the key in that registry (h.rg: the entries)
ViaReg(t) == IsTup(t, 3) /\ Elem(t, 1) = TAtom("via") /\ Elem(t, 2) = TAtom("Elixir.Registry")
             /\ IsTuple(Elem(t, 3)) /\ Len(Elem(t, 3).t) \in {2, 3}
ViaIn(t, gla_rg, gla_alive) ==
  LET hit == {e \in gla_rg : e.reg = Elem(Elem(t, 3), 1) /\ e.key = Elem(Elem(t, 3), 2)
                         /\ e.pid \in gla_alive}
  IN  IF hit = {} THEN "noproc" ELSE (CHOOSE e \in hit : TRUE).pid
\* Such a name is for a registry that is started and has unique keys: of
\* any other, Registry.whereis_name/1 raises ArgumentError (rgk: the
\* registries, [name, kind, owner]).
ViaBad(t, gla_rgk, gla_alive) ==
  ViaReg(t) /\ ~\E e \in gla_rgk : e.name = Elem(Elem(t, 3), 1) /\ e.kind = TAtom("unique")
                                 /\ e.owner \in gla_alive
NameOf(x, h) == LET live == {e \in h.reg : e[1] = x /\ e[2] \in h.alive}
                IN  IF ViaReg(x) THEN ViaIn(x, h.rg, h.alive)
                    ELSE IF live # {} THEN (CHOOSE e \in live : TRUE)[2] ELSE LET q == Resolve(x) IN IF q = "noproc" \/ GlaNodes = {} \/ h.sites[q] = h.site THEN q ELSE "noproc"
Registered(x, h) == NameOf(x, h) # "noproc" /\ NameOf(x, h) \in h.alive
\* the group leader of a node (the kernel's GlaIoAt)
GlaIoName(gla_n) == "gla_io@" \o gla_n.a
\* GenServer.whereis/1: a pid as it is, the pid behind a name, or nil
ProcessNode(x,h) == IF IsPid(x) /\ \E gla_n \in GlaNodes : x.p = GlaIoName(gla_n)
                     THEN Ok(CHOOSE gla_n \in GlaNodes : x.p = GlaIoName(gla_n))
                     ELSE IF IsPid(x) /\ x.p \in DOMAIN h.sites THEN Ok(h.sites[x.p])
                     ELSE IF IsRef(x) /\ x.r[1] \in DOMAIN h.sites THEN Ok(h.sites[x.r[1]])
                     ELSE IF Is(x,"e") /\ x.e[1] \in DOMAIN h.sites THEN Ok(h.sites[x.e[1]])
                     ELSE NodeOf(x)
WhereisG(x, h) == IF IsPid(x) THEN Ok(x)
                  ELSE IF IsTup(x, 2) /\ Elem(x, 1) = TAtom("global")
                  THEN LET rows == {e \in h.gn : e[1] = Elem(x, 2)}
                       IN Ok(IF rows = {} THEN TAtom("nil") ELSE TPid((CHOOSE e \in rows : TRUE)[2]))
                  ELSE IF IsTup(x, 2) /\ IsAtom(Elem(x, 1)) /\ Elem(x, 1) # TAtom("global") /\ Elem(x, 2) \in GlaNodes
                  THEN IF Elem(x, 2) # h.site THEN Ok(x)
                       ELSE IF Registered(Elem(x, 1), h) THEN Ok(TPid(NameOf(Elem(x, 1), h))) ELSE Ok(TAtom("nil"))
                  ELSE IF GlaViaOther(x) THEN Err(TTup(<<TAtom("$gla_unsupported"), TAtom(GlaViaText(x, "whereis_name/1", "a lookup"))>>))
                  ELSE IF ViaBad(x, h.rgk, h.alive) THEN BadArg
                  ELSE IF Registered(x, h) THEN Ok(TPid(NameOf(x, h))) ELSE Ok(TAtom("nil"))
\* erlang:module_loaded/1: the modules in the model are loaded, of others it
\* is not known.
ModuleLoaded(x, gla_mods) ==
  IF ~IsAtom(x) THEN BadArg
  ELSE IF x \in gla_mods THEN Ok(True)
  ELSE Err(TTup(<<TAtom("$gla_unsupported"),
                  TAtom("erlang:module_loaded/1 of " \o x.a \o ", which is neither a module of the scenario nor of a library the model has: whether it is loaded is not known")>>))
\* Process.whereis/1 (none = nil) and erlang:whereis/1 (undefined): atoms only
WhereisA(x, gla_noRegistration, h) == IF ~IsAtom(x) THEN BadArg
                        ELSE IF Registered(x, h) THEN Ok(TPid(NameOf(x, h))) ELSE Ok(gla_noRegistration)

\* process_info(pid, registered_name): `dead` for a process that is gone,
\* `none` for one without a name (Erlang: undefined and []; Elixir: nil
\* and {:registered_name, []})
InfoRegName(x, dead, gla_noRegistration, h) ==
  IF ~IsPid(x) THEN BadArg
  ELSE LET q   == PidOf(x)
           dyn == {e \in h.reg : e[2] = q}
           tag(n) == Ok(TTup(<<TAtom("registered_name"), n>>))
       IN  IF q \in DOMAIN h.sites /\ h.sites[q] # h.site THEN BadArg
           ELSE IF q \notin h.alive THEN Ok(dead)
           ELSE IF dyn # {} THEN tag((CHOOSE e \in dyn : TRUE)[1])
           ELSE IF StaticName(q) # Nil THEN tag(StaticName(q))
           ELSE Ok(gla_noRegistration)

\* process_info(self(), links): the processes it is linked to (in the order
\* of the scenario's processes; the BEAM's order is not specified). Of
\* another process: not modelled.
RECURSIVE PidSeq(_)
PidSeq(S) == IF S = {} THEN <<>>
             ELSE LET q == CHOOSE q \in S : \A r \in S : PidRank(q) <= PidRank(r)
                  IN  <<TPid(q)>> \o PidSeq(S \ {q})
InfoTrap(self, x, h) ==
  IF ~IsPid(x) THEN BadArg
  ELSE IF PidOf(x) # self THEN Err(Unsupported(-8))
  ELSE Ok(TTup(<<TAtom("trap_exit"), Bool(h.trap)>>))
InfoLinks(self, x, h) ==
  IF ~IsPid(x) THEN BadArg
  ELSE IF PidOf(x) # self THEN Err(Unsupported(-8))
  ELSE Ok(TTup(<<TAtom("links"), TList(PidSeq(h.links))>>))

\* ---- enumerables -----------------------------------------------------------
\* Lists in their own order. Maps and MapSets in key order: that is what the
\* BEAM does for maps of up to 32 keys whose keys are not atoms; it is not a
\* language guarantee, and the manifest records it as an assumption.
IsStruct(x, name) == IsMap(x) /\ HasKey(x, TAtom("__struct__"))
                     /\ MapGet(x, TAtom("__struct__")) = TAtom(name)
NotEnumerable == Err(TTup(<<TAtom("$gla_unsupported"), TInt(0)>>))
\* first..last//step as the sequence of its integers
RangeSeq(x) ==
  LET f == MapGet(x, TAtom("first")).i
      l == MapGet(x, TAtom("last")).i
      s == MapGet(x, TAtom("step")).i
      n == IF s > 0 THEN (IF l < f THEN 0 ELSE (l - f) \div s + 1)
           ELSE (IF f < l THEN 0 ELSE (f - l) \div (0 - s) + 1)
  IN  [i \in 1..n |-> TInt(f + (i - 1) * s)]
ToSeq(x) ==
  IF IsList(x) THEN Ok(x.l)
  ELSE IF IsStruct(x, "Elixir.Range") THEN Ok(RangeSeq(x))
  ELSE IF IsStruct(x, "Elixir.MapSet") THEN Ok(MapKeysSeq(MapGet(x, TAtom("map"))))
  ELSE IF IsMap(x) /\ ~HasKey(x, TAtom("__struct__")) THEN Ok(MapPairsSeq(x))
  ELSE NotEnumerable

Truthy(v) == v # False /\ v # TAtom("nil")

RECURSIVE FoldSeq(_, _, _, _, _), FoldWhile(_, _, _, _, _), MapSeq(_, _, _, _, _),
          FindSeq(_, _, _, _, _), FilterSeq(_, _, _, _, _), FoldMap(_, _, _, _, _, _), FoldIt(_, _, _, _, _),
          MergeWith(_, _, _, _, _, _), AllSeq(_, _, _, _), AnySeq(_, _, _, _),
          FilterStrict(_, _, _, _, _)
FunN(f, n) == IsFun(f) /\ f.f[2] = n

\* Each of these calls a closure, which may change the heap h, so the heap is
\* passed along and returned: OkH(value, heap) or Err(reason).

FoldSeq(self, s, gla_acc, f, h) ==          \* f.(element, acc)
  IF s = <<>> THEN OkH(gla_acc, h)
  ELSE CHOOSE gla_c \in {(IF r.ok THEN FoldSeq(self, Tail(s), r.v, f, r.h) ELSE r) : r \in {ApplyFun(self, f, <<Head(s), gla_acc>>, h)}} : TRUE

FoldWhile(self, s, gla_acc, f, h) ==        \* f returns {:cont, acc} or {:halt, acc}
  IF s = <<>> THEN OkH(gla_acc, h)
  ELSE CHOOSE gla_c \in {(IF ~r.ok THEN r
           ELSE IF IsTup(r.v, 2) /\ Elem(r.v, 1) = TAtom("cont")
           THEN FoldWhile(self, Tail(s), Elem(r.v, 2), f, r.h)
           ELSE IF IsTup(r.v, 2) /\ Elem(r.v, 1) \in {TAtom("halt"), TAtom("suspend")} THEN OkH(Elem(r.v, 2), r.h)
           ELSE ErrC(TAtom("error"), TAtom("function_clause"), r.h)) : r \in {ApplyFun(self, f, <<Head(s), gla_acc>>, h)}} : TRUE

MapSeq(self, s, f, done, h) ==
  IF s = <<>> THEN OkH(TList(done), h)
  ELSE CHOOSE gla_c \in {(IF r.ok THEN MapSeq(self, Tail(s), f, Append(done, r.v), r.h) ELSE r) : r \in {ApplyFun(self, f, <<Head(s)>>, h)}} : TRUE

FilterSeq(self, s, f, done, h) ==
  IF s = <<>> THEN OkH(TList(done), h)
  ELSE CHOOSE gla_c \in {(IF ~r.ok THEN r
           ELSE FilterSeq(self, Tail(s), f,
                          IF Truthy(r.v) THEN Append(done, Head(s)) ELSE done, r.h)) : r \in {ApplyFun(self, f, <<Head(s)>>, h)}} : TRUE

FilterStrict(self, s, f, done, h) ==
  IF s = <<>> THEN OkH(TList(done), h)
  ELSE CHOOSE gla_c \in {(IF ~r.ok THEN r
           ELSE IF r.v = True THEN FilterStrict(self, Tail(s), f, Append(done, Head(s)), r.h)
           ELSE IF r.v = False THEN FilterStrict(self, Tail(s), f, done, r.h)
           ELSE ErrC(TAtom("error"), TTup(<<TAtom("bad_filter"), r.v>>), r.h)) : r \in {ApplyFun(self, f, <<Head(s)>>, h)}} : TRUE

FindSeq(self, s, default, f, h) ==
  IF s = <<>> THEN OkH(default, h)
  ELSE CHOOSE gla_c \in {(IF ~r.ok THEN r
           ELSE IF Truthy(r.v) THEN OkH(Head(s), r.h)
           ELSE FindSeq(self, Tail(s), default, f, r.h)) : r \in {ApplyFun(self, f, <<Head(s)>>, h)}} : TRUE

AllSeq(self, s, f, h) ==
  IF s = <<>> THEN OkH(True, h)
  ELSE CHOOSE gla_c \in {(IF ~r.ok THEN r
           ELSE IF Truthy(r.v) THEN AllSeq(self, Tail(s), f, r.h) ELSE OkH(False, r.h)) : r \in {ApplyFun(self, f, <<Head(s)>>, h)}} : TRUE

AnySeq(self, s, f, h) ==
  IF s = <<>> THEN OkH(False, h)
  ELSE CHOOSE gla_c \in {(IF ~r.ok THEN r
           ELSE IF Truthy(r.v) THEN OkH(True, r.h) ELSE AnySeq(self, Tail(s), f, r.h)) : r \in {ApplyFun(self, f, <<Head(s)>>, h)}} : TRUE

\* maps:fold/3: f.(key, value, acc), over keys in order
FoldMap(self, ks, m, gla_acc, f, h) ==
  IF ks = <<>> THEN OkH(gla_acc, h)
  ELSE CHOOSE gla_c \in {(IF r.ok THEN FoldMap(self, Tail(ks), m, r.v, f, r.h) ELSE r) : r \in {ApplyFun(self, f, <<Head(ks), m.m[Head(ks)], gla_acc>>, h)}} : TRUE

FoldIt(self, gla_it, gla_acc, f, h) ==
  IF gla_it = TAtom("none") THEN OkH(gla_acc, h)
  ELSE IF ~IsTup(gla_it, 3) THEN BadMap(gla_it)
  ELSE CHOOSE c \in {(IF r.ok THEN FoldIt(self, Elem(gla_it, 3), r.v, f, r.h) ELSE r) :
                   r \in {ApplyFun(self, f, <<Elem(gla_it, 1), Elem(gla_it, 2), gla_acc>>, h)}} : TRUE

\* maps:merge_with/3: f.(key, value1, value2) for keys in both
MergeWith(self, ks, a, gla_acc, f, h) ==
  IF ks = <<>> THEN OkH(gla_acc, h)
  ELSE LET k == Head(ks)
       IN  IF ~HasKey(a, k) THEN MergeWith(self, Tail(ks), a, gla_acc, f, h)
           ELSE CHOOSE gla_c \in {(IF r.ok THEN MergeWith(self, Tail(ks), a, MapPutRaw(gla_acc, k, r.v), f, r.h)
                    ELSE r) : r \in {ApplyFun(self, f, <<k, a.m[k], gla_acc.m[k]>>, h)}} : TRUE

\* Results are bound by ranging over a singleton set, not with LET: see the
\* note on bind_result in the compiler (TLC's level analysis of lazy values).
WithSeq(x, Op(_)) == CHOOSE gla_c \in {(IF s.ok THEN Op(s.v) ELSE s) : s \in {ToSeq(x)}} : TRUE

EnumReduce(self, gla_en, gla_acc, f, h)      == IF gla_en = Nil /\ ~FunN(f, 2) THEN Err(TAtom("function_clause"))
                                        ELSE WithSeq(gla_en, LAMBDA s : FoldSeq(self, s, gla_acc, f, h))
EnumReduceWhile(self, gla_en, gla_acc, f, h) == WithSeq(gla_en, LAMBDA s : FoldWhile(self, s, gla_acc, f, h))
EnumMap(self, gla_en, f, h)              == IF gla_en = Nil /\ ~FunN(f, 1) THEN Err(TAtom("function_clause"))
                                        ELSE WithSeq(gla_en, LAMBDA s : MapSeq(self, s, f, <<>>, h))
EnumFilter(self, gla_en, f, h)           == WithSeq(gla_en, LAMBDA s : FilterSeq(self, s, f, <<>>, h))
EnumFind(self, gla_en, f, h)             == WithSeq(gla_en, LAMBDA s : FindSeq(self, s, TAtom("nil"), f, h))
EnumAll(self, gla_en, f, h)              == WithSeq(gla_en, LAMBDA s : AllSeq(self, s, f, h))
EnumAny(self, gla_en, f, h)              == WithSeq(gla_en, LAMBDA s : AnySeq(self, s, f, h))
EnumEach(self, gla_en, f, h) ==
  IF gla_en = Nil /\ ~FunN(f, 1) THEN Err(TAtom("function_clause")) ELSE
  WithSeq(gla_en, LAMBDA s :
    CHOOSE gla_c \in {(IF r.ok THEN OkH(TAtom("ok"), r.h) ELSE r) :
                       r \in {MapSeq(self, s, f, <<>>, h)}} : TRUE)
EnumCount(gla_en)   == WithSeq(gla_en, LAMBDA s : Ok(TInt(Len(s))))
\* the list of :lists.foreach/2 (gla_each), foldl/3 or map/2 with effects
GlaListArg(x, gla_each) ==
  IF IsList(x) THEN Ok(x)
  ELSE IF IsImp(x) THEN Err(Unsupported(-15))   \* (its elements come first)
  ELSE IF gla_each THEN Err(TAtom("function_clause"))
  ELSE Err(TTup(<<TAtom("case_clause"), x>>))
EnumToList(gla_en)  == WithSeq(gla_en, LAMBDA s : Ok(TList(s)))
EnumReverse(gla_en) == WithSeq(gla_en, LAMBDA s : Ok(TList(Rev(s))))
EnumSort(gla_en)    == WithSeq(gla_en, LAMBDA s : Ok(TList(SortTerms(s))))
EnumMember(gla_en, x) == WithSeq(gla_en, LAMBDA s : Ok(Bool(\E i \in 1..Len(s) : s[i] = x)))
EnumEmpty(gla_en)   == WithSeq(gla_en, LAMBDA s : Ok(Bool(s = <<>>)))

\* The functions of lists have `when is_function(F, N)`: what is no such
\* function is a function_clause, also with an empty list. With something
\* that is no list they end with a reason that differs between releases
\* of OTP (case_clause, bad_generator, function_clause): not modelled.
ListsFoldl(self, f, gla_acc, l, h) == IF ~FunN(f, 2) THEN Err(TAtom("function_clause"))
                                  ELSE IF IsList(l) THEN FoldSeq(self, l.l, gla_acc, f, h)
                                  ELSE Err(Unsupported(-15))
ListsMap(self, f, l, h)        == IF ~FunN(f, 1) THEN Err(TAtom("function_clause"))
                                  ELSE IF IsList(l) THEN MapSeq(self, l.l, f, <<>>, h)
                                  ELSE Err(Unsupported(-15))
\* (filter/2 is a comprehension: a result that is no boolean is bad_filter)
ListsFilter(self, f, l, h)     == IF ~FunN(f, 1) THEN Err(TAtom("function_clause"))
                                  ELSE IF IsList(l) THEN FilterStrict(self, l.l, f, <<>>, h)
                                  ELSE Err(Unsupported(-15))
MapsFold(self, f, gla_acc, m, h)   == IF ~FunN(f, 3) THEN BadArg
                                  ELSE IF IsMap(m) THEN FoldMap(self, MapKeysSeq(m), m, gla_acc, f, h)
                                  ELSE IF IsMapIt(m) THEN FoldMap(self, ItKeys(m), m.it, gla_acc, f, h)
                                  ELSE FoldIt(self, m, gla_acc, f, h)
MapsMergeWith(self, f, a, b, h) ==
  IF ~FunN(f, 3) THEN BadArg
  ELSE IF ~IsMap(a) THEN BadMap(a) ELSE IF ~IsMap(b) THEN BadMap(b)
  ELSE MergeWith(self, MapKeysSeq(b), a, MapsMerge(a, b).v, f, h)
\* ===========================================================================

\* map.field on something whose shape the compiler could not see
NoParensRemote(x, key) ==
  IF IsMap(x) THEN Ok(TTup(<<TAtom("error"), TTup(<<TAtom("badkey"), key, x>>)>>))
  ELSE IF IsAtom(x) /\ ~IsBool(x) /\ x # TAtom("nil") THEN NotEnumerable   \* Mod.fun without ()
  ELSE Ok(TTup(<<TAtom("error"), TTup(<<TAtom("badmap"), x>>)>>))

\* ===========================================================================
\* ETS tables that are private to one process.
\*
\* A heap is [next |-> counter, tabs |-> function from table id to table].
\* A table is [type, keypos, objs], objs being a sequence of tuples: in key
\* order for set and ordered_set (the BEAM gives no order for set), in
\* insertion order for bag and duplicate_bag.
\* A table id is the name of a named table, or [e |-> <<owner, n>>].
\* Needs the generated MsVar(s): n for the atom '$n', 0 for any other atom.
\* ===========================================================================
SharedEts == Err(Unsupported(-1))   \* a table used by a process that does not own it
\* A table is [type, keypos, objs, owner, prot, heir]. A step sees every
\* table (h.tabs); whose it is and who may use it is in the table. Use by a
\* process other than the owner needs the scenario's shared_ets option,
\* which makes every ETS call a step of its own (GlaSharedEts, generated).
NoHeir == <<>>
MsUnknown == Err(Unsupported(-2))   \* a match specification function that is not modelled

EtsOpt(opts, s) == \E i \in 1..Len(opts) : opts[i] = TAtom(s)
\* Of options that exclude each other the last one counts; `set` and
\* `protected`, the defaults, change nothing wherever they stand.
EtsLastOf(opts, names, default) ==
  LET S == {i \in 1..Len(opts) : IsAtom(opts[i]) /\ opts[i].a \in names}
  IN  IF S = {} THEN default ELSE opts[CHOOSE i \in S : \A j \in S : j <= i].a
EtsType(opts) == EtsLastOf(opts, {"ordered_set", "bag", "duplicate_bag"}, "set")
EtsProt(opts) == EtsLastOf(opts, {"public", "private"}, "protected")
EtsKeypos(opts) ==
  LET S == {i \in 1..Len(opts) : IsTup(opts[i], 2) /\ Elem(opts[i], 1) = TAtom("keypos")}
  IN  IF S = {} THEN 1 ELSE IntOf(Elem(opts[CHOOSE i \in S : \A j \in S : j <= i], 2))
\* OTP 28 added {heir, Pid}: transfer the table without sending a message.
IsHeirOpt(o) == (IsTup(o, 3) \/ (GlaOtp >= 28 /\ IsTup(o, 2)))
                /\ Elem(o, 1) = TAtom("heir") /\ IsPid(Elem(o, 2))
HeirOpt(o) == IsHeirOpt(o) \/ o = TTup(<<TAtom("heir"), TAtom("none")>>)
\* What ets:new/2 takes; anything else is badarg.
EtsOptOk(o) ==
  \/ IsAtom(o) /\ o.a \in {"set", "ordered_set", "bag", "duplicate_bag", "public", "protected",
                           "private", "named_table", "compressed"}
  \/ IsTup(o, 2) /\ Elem(o, 1) = TAtom("keypos") /\ IsInt(Elem(o, 2)) /\ Elem(o, 2).i >= 1
  \/ HeirOpt(o)
  \/ IsTup(o, 2) /\ Elem(o, 1) \in {TAtom("read_concurrency"), TAtom("decentralized_counters")}
                 /\ IsBool(Elem(o, 2))
  \/ IsTup(o, 2) /\ Elem(o, 1) = TAtom("write_concurrency")
                 /\ (IsBool(Elem(o, 2)) \/ Elem(o, 2) = TAtom("auto"))

EtsHeir(opts) ==
  LET S == {i \in 1..Len(opts) : HeirOpt(opts[i])}
  IN  IF S = {} THEN NoHeir
      ELSE LET o == opts[CHOOSE i \in S : \A j \in S : j <= i]
           IN IF IsHeirOpt(o) THEN <<PidOf(Elem(o, 2))>> \o SubSeq(o.t, 3, Len(o.t))
              ELSE NoHeir

\* what monotonic_time reads with the scenario's clock
ClockNow(h) == Ok(TInt(h.now))
ClockIn(h, gla_unit) == ConvertTime(TInt(h.now), TAtom("native"), gla_unit)

\* The process dictionary: h.pd, a function from keys to values. `none` is
\* what stands for "no value" (nil for Process, undefined for :erlang).
\* (Process takes a stored undefined for no value; for :erlang it is `none`.)
PdHas(h, k) == k \in DOMAIN h.pd /\ h.pd[k] # TAtom("undefined")
PdGet(k, gla_noRegistration, h) == OkH(IF PdHas(h, k) THEN h.pd[k] ELSE gla_noRegistration, h)
PdPut(k, v, gla_noRegistration, h) ==
  OkH(IF PdHas(h, k) THEN h.pd[k] ELSE gla_noRegistration,
      [h EXCEPT !.pd = [x \in DOMAIN h.pd \cup {k} |-> IF x = k THEN v ELSE h.pd[x]]])
\* get_keys/0, get_keys/1, get/0 (in term order; the BEAM's order is not
\* specified)
PdKeys(h) == Ok(TList(SortTermSet(DOMAIN h.pd)))
PdKeysOf(v, h) == Ok(TList(SortTermSet({k \in DOMAIN h.pd : h.pd[k] = v})))
PdAll(h) == LET ks == SortTermSet(DOMAIN h.pd)
            IN  Ok(TList([i \in 1..Len(ks) |-> TTup(<<ks[i], h.pd[ks[i]]>>)]))
PdErase(k, gla_noRegistration, h) ==
  OkH(IF PdHas(h, k) THEN h.pd[k] ELSE gla_noRegistration,
      [h EXCEPT !.pd = [x \in DOMAIN h.pd \ {k} |-> h.pd[x]]])

HeapPut(tabs, t, tab) == [x \in DOMAIN tabs \cup {t} |-> IF x = t THEN tab ELSE tabs[x]]
TabKey(h, id) ==
  IF ~Is(id, "e") \/ id \in DOMAIN h.tabs THEN id
  ELSE LET gla_keys == {t \in DOMAIN h.tabs : h.tabs[t].id = id}
       IN IF gla_keys = {} THEN id ELSE CHOOSE t \in gla_keys : TRUE
HasTab(h, t) == t \in DOMAIN h.tabs
SetTab(h, t, tab) == [h EXCEPT !.tabs = HeapPut(@, t, tab)]

\* crash points: see TabUsed
GlaWriteStep(self) == GlaOwnerEtsSteps /\ self \in GlaStepProcs
GlaStepMark(self, h) == IF self \in GlaStepProcs /\ h.uses = 0 THEN [h EXCEPT !.uses = 1] ELSE h

LocalHeir(o, h) == ~IsHeirOpt(o) \/ PidOf(Elem(o, 2)) \notin DOMAIN h.sites
                   \/ h.sites[PidOf(Elem(o, 2))] = h.site

GlaUsed(h) == [h EXCEPT !.uses = @ + 1]
GlaBadArgUsed(h) == ErrC(TAtom("error"), TAtom("badarg"), GlaUsed(h))
EtsNew(self, name, opts, h) ==
  IF ~IsList(opts) \/ ~IsAtom(name) THEN BadArg
  ELSE IF \E i \in 1..Len(opts.l) : (~EtsOptOk(opts.l[i]) \/ ~LocalHeir(opts.l[i], h)) THEN BadArg
  ELSE LET gla_tid == IF EtsOpt(opts.l, "named_table") THEN name ELSE [e |-> <<self, h.next>>]
           tab == [type |-> EtsType(opts.l), keypos |-> EtsKeypos(opts.l), objs |-> <<>>,
                   owner |-> self, name |-> name, id |-> [e |-> <<self, h.next>>],
                   prot |-> EtsProt(opts.l),
                   heir |-> EtsHeir(opts.l), fixed |-> <<>>]
           \* The name is shared even when only the owner can use the table.
           \* Another process can claim it, or release it after a failed claim.
           gla_seen == IsAtom(gla_tid)
       IN  IF HasTab(h, gla_tid)               \* the name is taken
           THEN IF gla_seen THEN GlaBadArgUsed(h) ELSE BadArg
           ELSE OkH(gla_tid, [h EXCEPT !.next = @ + 1, !.tabs = HeapPut(@, gla_tid, tab),
                                   !.uses = IF gla_seen \/ (GlaWriteStep(self) /\ tab.heir # NoHeir)
                                            THEN @ + 1 ELSE @])

\* Runs Op on the table, or fails the way the BEAM would. WithTab is for
\* reading (the owner, or anybody unless the table is private), WithTabW
\* for writing (the owner, or anybody if the table is public), WithOwned
\* for what only the owner may do.
\* h.uses counts the uses, in one step, of tables that other processes can
\* see (a look at a table that is gone included).
\*
\* Crash points (ets_steps: :owner; generated: GlaOwnerEtsSteps, GlaStepProcs,
\* the processes of extra_steps_in:). A write of a table nobody else can
\* see is not counted above, so two of them are one step and no exit
\* signal comes between them. With the option a write (w) counts when the
\* table has an heir, before or after it: the heir is who can tell that
\* the owner was killed between two writes. A table without an heir is
\* gone with its owner, and a kill between two writes of it leaves what a
\* kill before the first leaves.
\* GlaStepMark (yield_after:): the step ends here, whatever was used.
\* A use that fails has looked at the table too (the key is not there).
TabUsed(self, t, w, tab, r, h) ==
  IF "h" \in DOMAIN r
     /\ \/ GlaSharedEts /\ tab.prot # "private"
        \/ t \notin DOMAIN r.h.tabs /\ (GlaSharedEts \/ IsAtom(t))
        \/ /\ w /\ GlaWriteStep(self)
           /\ tab.heir # NoHeir \/ (t \in DOMAIN r.h.tabs /\ r.h.tabs[t].heir # NoHeir)
  THEN [r EXCEPT !.h.uses = @ + 1]
  ELSE IF ~r.ok /\ "h" \notin DOMAIN r /\ GlaSharedEts /\ tab.prot # "private" /\ ~Uncatchable(r.v)
  THEN ErrC(TAtom("error"), r.v, GlaUsed(h))
  ELSE r
TabAccess(self, t, h, w, ok(_), Op(_)) ==
  IF ~HasTab(h, t)
  THEN IF GlaSharedEts THEN GlaBadArgUsed(h)
       ELSE BadArg
  ELSE IF h.tabs[t].owner # self /\ ~GlaSharedEts THEN SharedEts
  \* A refused access can succeed on the next try after setopts.
  ELSE IF ~ok(h.tabs[t]) THEN IF GlaSharedEts THEN GlaBadArgUsed(h) ELSE BadArg
  ELSE TabUsed(self, t, w, h.tabs[t], Op(h.tabs[t]), h)
WithTab(self, t, h, Op(_)) ==
  TabAccess(self, t, h, FALSE, LAMBDA tab : tab.owner = self \/ tab.prot # "private", Op)
WithTabW(self, t, h, Op(_)) ==
  TabAccess(self, t, h, TRUE, LAMBDA tab : tab.owner = self \/ tab.prot = "public", Op)
WithOwned(self, t, h, Op(_)) ==
  TabAccess(self, t, h, TRUE, LAMBDA tab : tab.owner = self, Op)

KeyOf(tab, o) == o.t[tab.keypos]
IsObj(tab, o) == IsTuple(o) /\ Len(o.t) >= tab.keypos
KeyMatches(tab, o, k) == IF tab.type = "ordered_set" THEN TermEqv(KeyOf(tab, o), k) ELSE KeyOf(tab, o) = k
Keyed(tab) == tab.type \in {"set", "ordered_set"}

RECURSIVE GlaKeyPos(_, _, _, _, _), InsertAll(_, _)
\* the first position in i..j whose key is not less than k, j if there is
\* none before it (objs is in key order)
GlaKeyPos(objs, tab, k, i, j) ==
  IF i = j THEN i
  ELSE LET m == (i + j) \div 2
       IN  IF TermLess(KeyOf(tab, objs[m]), k) THEN GlaKeyPos(objs, tab, k, m + 1, j)
           ELSE GlaKeyPos(objs, tab, k, i, m)
InsertByKey(objs, tab, o) ==
  LET n == GlaKeyPos(objs, tab, KeyOf(tab, o), 1, Len(objs) + 1)
  IN  IF tab.type = "ordered_set" /\ n <= Len(objs) /\ KeyMatches(tab, objs[n], KeyOf(tab, o))
      THEN [objs EXCEPT ![n] = o]
      ELSE SubSeq(objs, 1, n - 1) \o <<o>> \o SubSeq(objs, n, Len(objs))

InsertOne(tab, o) ==
  \* In an ordered_set only the lower bound can match. A set can hold
  \* distinct keys that compare equal in term order (e.g. 1 and 1.0).
  IF tab.type = "ordered_set" THEN [tab EXCEPT !.objs = InsertByKey(@, tab, o)]
  ELSE IF tab.type = "set"
  THEN [tab EXCEPT !.objs =
          InsertByKey(SelectSeq(@, LAMBDA x : ~KeyMatches(tab, x, KeyOf(tab, o))), tab, o)]
  ELSE IF tab.type = "bag" /\ (\E i \in 1..Len(tab.objs) : tab.objs[i] = o) THEN tab
  ELSE [tab EXCEPT !.objs = Append(@, o)]

\* Keep the recursion shallow while applying the rows in input order.
InsertAll(tab, gla_os) ==
  IF gla_os = <<>> THEN tab
  ELSE IF Len(gla_os) = 1 THEN InsertOne(tab, Head(gla_os))
  ELSE LET m == Len(gla_os) \div 2
       IN  InsertAll(InsertAll(tab, SubSeq(gla_os, 1, m)), SubSeq(gla_os, m + 1, Len(gla_os)))

ObjSeq(x) == IF IsList(x) THEN x.l ELSE <<x>>
HasKeyIn(tab, k) == \E i \in 1..Len(tab.objs) : KeyMatches(tab, tab.objs[i], k)

EtsInsert(self, t, x, h) ==
  WithTabW(self, t, h, LAMBDA tab :
    IF \A i \in 1..Len(ObjSeq(x)) : IsObj(tab, ObjSeq(x)[i])
    THEN OkH(True, SetTab(h, t, InsertAll(tab, ObjSeq(x))))
    ELSE BadArg)

EtsInsertNew(self, t, x, h) ==
  WithTabW(self, t, h, LAMBDA tab :
    IF ~(\A i \in 1..Len(ObjSeq(x)) : IsObj(tab, ObjSeq(x)[i])) THEN BadArg
    ELSE IF \E i \in 1..Len(ObjSeq(x)) : HasKeyIn(tab, KeyOf(tab, ObjSeq(x)[i]))
    THEN OkH(False, h)
    ELSE OkH(True, SetTab(h, t, InsertAll(tab, ObjSeq(x)))))

EtsLookup(self, t, k, h) ==
  WithTab(self, t, h, LAMBDA tab :
    OkH(TList(SelectSeq(tab.objs, LAMBDA o : KeyMatches(tab, o, k))), h))

EtsMember(self, t, k, h) ==
  WithTab(self, t, h, LAMBDA tab : OkH(Bool(HasKeyIn(tab, k)), h))

EtsDelete2(self, t, k, h) ==
  WithTabW(self, t, h, LAMBDA tab :
    OkH(True, SetTab(h, t, [tab EXCEPT !.objs = SelectSeq(@, LAMBDA o : ~KeyMatches(tab, o, k))])))

\* take/2: the objects with the key, which are gone from the table then
EtsTake(self, t, k, h) ==
  WithTabW(self, t, h, LAMBDA tab :
    OkH(TList(SelectSeq(tab.objs, LAMBDA o : KeyMatches(tab, o, k))),
        SetTab(h, t, [tab EXCEPT !.objs = SelectSeq(@, LAMBDA o : ~KeyMatches(tab, o, k))])))

EtsDelete1(self, t, h) ==
  WithTabW(self, t, h, LAMBDA tab :
    OkH(True, [h EXCEPT !.tabs = [x \in DOMAIN h.tabs \ {t} |-> h.tabs[x]]]))

EtsDeleteObject(self, t, obj, h) ==
  WithTabW(self, t, h, LAMBDA tab :
    IF ~IsObj(tab, obj) THEN BadArg
    ELSE OkH(True, SetTab(h, t, [tab EXCEPT !.objs = SelectSeq(@, LAMBDA o : o # obj)])))

\* first/1 and last/1: the keys are in order for set and ordered_set here.
\* (last/1 of a table that is not an ordered_set is first/1.)
EndOfTable == TAtom("$end_of_table")
EtsFirst(self, t, h) ==
  WithTab(self, t, h, LAMBDA tab :
    OkH(IF tab.objs = <<>> THEN EndOfTable ELSE KeyOf(tab, tab.objs[1]), h))
EtsLast(self, t, h) ==
  WithTab(self, t, h, LAMBDA tab :
    OkH(IF tab.objs = <<>> THEN EndOfTable
        ELSE IF tab.type = "ordered_set" THEN KeyOf(tab, tab.objs[Len(tab.objs)])
        ELSE KeyOf(tab, tab.objs[1]), h))

\* next/2 and prev/2, on the same order as first/1 and last/1 (which for a
\* set is the order of the keys here, not the BEAM's). A key that is not
\* in the table: the next greater one of an ordered_set, badarg of a set.
EtsStep(self, t, k, h, gla_fwd) ==
  WithTab(self, t, h, LAMBDA tab :
    LET keys == [i \in 1..Len(tab.objs) |-> KeyOf(tab, tab.objs[i])]
        gla_past == {i \in 1..Len(keys) : IF gla_fwd THEN TermLess(k, keys[i]) ELSE TermLess(keys[i], k)}
        gla_pick == IF gla_fwd THEN CHOOSE i \in gla_past : \A j \in gla_past : i <= j
                ELSE CHOOSE i \in gla_past : \A j \in gla_past : i >= j
    IN  IF ~Keyed(tab) THEN Err(Unsupported(-20))
        \* Hash tables treat a stored '$end_of_table' like any other key.
        ELSE IF tab.type = "ordered_set" /\ k = EndOfTable THEN BadArg
        \* (a key that was deleted from a fixed set still has a next one
        \* on the BEAM: which, depends on its order of the keys)
        ELSE IF tab.type = "set" /\ ~HasKeyIn(tab, k)
        THEN IF DOMAIN tab.fixed = {} THEN BadArg ELSE Err(Unsupported(-21))
        ELSE OkH(IF gla_past = {} THEN EndOfTable ELSE keys[gla_pick], h))
EtsNext(self, t, k, h) == EtsStep(self, t, k, h, TRUE)
EtsPrev(self, t, k, h) ==
  \* (prev/2 of a table that is not an ordered_set is next/2)
  IF t \in DOMAIN h.tabs /\ h.tabs[t].type = "set" THEN EtsStep(self, t, k, h, TRUE)
  ELSE EtsStep(self, t, k, h, FALSE)

EtsDeleteAllObjects(self, t, h) ==
  WithTabW(self, t, h, LAMBDA tab : OkH(True, SetTab(h, t, [tab EXCEPT !.objs = <<>>])))

\* safe_fixtable/2: who has fixed the table and how often (it is fixed
\* until each has released it as often; a process that ends stays). It matters to next/2 and prev/2 of a set
\* only, see EtsStep.
EtsSafeFixtable(self, t, gla_fixFlag, h) ==
  WithTab(self, t, h, LAMBDA tab :
    IF ~IsBool(gla_fixFlag) THEN BadArg
    ELSE LET f == tab.fixed
             n == IF self \in DOMAIN f THEN f[self] ELSE 0
             g == IF gla_fixFlag = True
                  THEN [p \in DOMAIN f \cup {self} |-> IF p = self THEN n + 1 ELSE f[p]]
                  ELSE IF n <= 1 THEN [p \in DOMAIN f \ {self} |-> f[p]]
                  ELSE [f EXCEPT ![self] = n - 1]
         IN  OkH(True, SetTab(h, t, [tab EXCEPT !.fixed = g])))

\* update_counter(Tab, Key, Incr | Op | [Op] [, Default]). Only a scalar
\* increment may omit the position. Every element of a list must be a tuple.
\* Nothing changes when one of the operations fails.
CounterTuple(op) == IsTuple(op) /\ Len(op.t) \in {2, 4} /\ \A i \in 1..Len(op.t) : IsInt(op.t[i])
CounterPos(tab, op) == IF IsInt(op) THEN tab.keypos + 1 ELSE op.t[1].i
CounterNew(o, tab, op) ==
  LET gla_incr == IF IsInt(op) THEN op.i ELSE op.t[2].i
      gla_sum  == o.t[CounterPos(tab, op)].i + gla_incr
  IN  IF IsTuple(op) /\ Len(op.t) = 4 /\ ((gla_incr >= 0 /\ gla_sum > op.t[3].i) \/ (gla_incr < 0 /\ gla_sum < op.t[3].i))
      THEN op.t[4].i ELSE gla_sum
RECURSIVE CounterRun(_, _, _, _)
CounterRun(o, tab, ops, gla_acc) ==
  IF ops = <<>> THEN [ok |-> TRUE, over |-> FALSE, o |-> o, vals |-> gla_acc]
  ELSE LET pos == CounterPos(tab, Head(ops))
       IN  IF pos < 1 \/ pos > Len(o.t) \/ pos = tab.keypos \/ ~IsInt(o.t[pos])
           THEN [ok |-> FALSE, over |-> FALSE, o |-> o, vals |-> gla_acc]
           ELSE LET v == CounterNew(o, tab, Head(ops))
                IN  IF v < MinInt \/ v > MaxInt THEN [ok |-> FALSE, over |-> TRUE, o |-> o, vals |-> gla_acc]
                    ELSE CounterRun(TTup([o.t EXCEPT ![pos] = TInt(v)]), tab, Tail(ops), Append(gla_acc, TInt(v)))
\* Internal markers have their own fields, disjoint from all BEAM terms.
NoDefault == [gla_no_default |-> TRUE]
EtsUpdateCounter4(self, t, k, up, default, h) ==
  WithTabW(self, t, h, LAMBDA tab :
    LET ops == ObjSeq(up)
        hit == SelectSeq(tab.objs, LAMBDA o : KeyMatches(tab, o, k))
        o0  == IF hit # <<>> THEN hit[1] ELSE TTup([default.t EXCEPT ![tab.keypos] = k])
    IN  IF ~Keyed(tab) \/ ~(IsInt(up) \/ (\A i \in 1..Len(ops) : CounterTuple(ops[i]))) THEN BadArg
        ELSE IF default # NoDefault /\ ~IsTuple(default) THEN BadArg
        ELSE IF (hit = <<>> \/ (default # NoDefault /\ GlaCounterDefaultRow)) /\ ~IsObj(tab, default) THEN BadArg
        ELSE LET r == CounterRun(o0, tab, ops, <<>>)
             IN  IF r.over THEN Err(IntOverflow)
                 ELSE IF ~r.ok THEN BadArg
                 ELSE OkH(IF IsList(up) THEN TList(r.vals) ELSE r.vals[1], SetTab(h, t, InsertOne(tab, r.o))))
EtsUpdateCounter3(self, t, k, up, h) == EtsUpdateCounter4(self, t, k, up, NoDefault, h)

EtsTab2List(self, t, h) == WithTab(self, t, h, LAMBDA tab : OkH(TList(tab.objs), h))

\* lookup_element(Tab, Key, Pos): badarg without the key (set tables)
EtsLookupElement(self, t, k, pos, h) ==
  WithTab(self, t, h, LAMBDA tab :
    LET hit == SelectSeq(tab.objs, LAMBDA o : KeyMatches(tab, o, k))
    IN  IF hit = <<>> \/ ~IsInt(pos) \/ pos.i < 1 \/ (\E i \in 1..Len(hit) : pos.i > Len(hit[i].t)) THEN BadArg
        ELSE IF Keyed(tab) THEN OkH(hit[1].t[pos.i], h)
        ELSE OkH(TList([i \in 1..Len(hit) |-> hit[i].t[pos.i]]), h))

\* update_element(Tab, Key, {Pos, Value} | [{Pos, Value}]): false without the key
RECURSIVE SetElems(_, _)
SetElems(o, ups) ==
  IF ups = <<>> THEN o
  ELSE SetElems(TTup([o.t EXCEPT ![Elem(Head(ups), 1).i] = Elem(Head(ups), 2)]), Tail(ups))
EtsUpdateElement(self, t, k, up, h) ==
  WithTabW(self, t, h, LAMBDA tab :
    LET ups == ObjSeq(up)
        ok  == \A i \in 1..Len(ups) : IsTup(ups[i], 2) /\ IsInt(Elem(ups[i], 1))
    IN  IF ~Keyed(tab) THEN BadArg
        ELSE IF ~HasKeyIn(tab, k) THEN OkH(False, h)   \* (whatever the update is)
        ELSE IF ~ok THEN BadArg
        ELSE IF \E i \in 1..Len(ups) : \E j \in 1..Len(tab.objs) :
                  /\ KeyMatches(tab, tab.objs[j], k)
                  /\ \/ Elem(ups[i], 1).i < 1 \/ Elem(ups[i], 1).i > Len(tab.objs[j].t)
                     \/ Elem(ups[i], 1).i = tab.keypos
        THEN BadArg
        ELSE OkH(True, SetTab(h, t, [tab EXCEPT !.objs =
               [j \in 1..Len(@) |-> IF KeyMatches(tab, @[j], k) THEN SetElems(@[j], ups) ELSE @[j]]])))

\* give_away(Tab, Pid, Data): the table changes owner and the new owner is
\* sent {'ETS-TRANSFER', Tab, FromPid, Data}. The message leaves with the
\* step (h.out).
Transfer(t, from, data) == TTup(<<TAtom("ETS-TRANSFER"), t, TPid(from), data>>)
EtsGiveAway(self, t, pid, data, h) ==
  WithOwned(self, t, h, LAMBDA tab :
    IF ~IsPid(pid) \/ PidOf(pid) = self \/ PidOf(pid) \notin h.alive
       \/ (PidOf(pid) \in DOMAIN h.sites /\ h.sites[PidOf(pid)] # h.site) THEN BadArg
    ELSE OkH(True, [SetTab(h, t, [tab EXCEPT !.owner = PidOf(pid)])
                      EXCEPT !.out = Append(@, <<PidOf(pid), Transfer(t, self, data)>>)]))

\* setopts(Tab, Opt | [Opt]), each option once at most:
\* {heir, Pid, Data} | {heir, Pid} | {heir, none} | {protection, P}
GlaProtOpt(o) == IsTup(o, 2) /\ Elem(o, 1) = TAtom("protection")
                 /\ Elem(o, 2) \in {TAtom("public"), TAtom("protected"), TAtom("private")}
EtsSetopts(self, t, gla_opt, h) ==
  WithOwned(self, t, h, LAMBDA tab :
    LET opts == ObjSeq(gla_opt)
        gla_heirs == {i \in 1..Len(opts) : HeirOpt(opts[i]) /\ LocalHeir(opts[i], h)}
        gla_prots == {i \in 1..Len(opts) : GlaProtOpt(opts[i])}
        gla_prot == IF gla_prots = {} THEN tab.prot ELSE Elem(opts[CHOOSE i \in gla_prots : TRUE], 2).a
        gla_tab == [tab EXCEPT !.heir = IF gla_heirs = {} THEN @ ELSE EtsHeir(opts), !.prot = gla_prot]
    IN IF opts = <<>> THEN OkH(True, h)
       ELSE IF gla_heirs \cup gla_prots = 1..Len(opts) /\ Cardinality(gla_heirs) <= 1 /\ Cardinality(gla_prots) <= 1
       \* info/2 can see the protection and heir of a private table
       THEN OkH(True, IF GlaSharedEts /\ tab.prot = "private" /\ gla_tab # tab
                      THEN GlaUsed(SetTab(h, t, gla_tab)) ELSE SetTab(h, t, gla_tab))
       ELSE BadArg)

\* info(Tab, Item) for owner, size, type, protection, keypos, named_table;
\* undefined for a table that does not exist. info(Tab) lists the same.
NoneItem == [gla_no_item |-> TRUE]
EtsInfoItem(tab, t, gla_item) ==
  CASE gla_item = TAtom("owner") -> TPid(tab.owner)
    [] gla_item = TAtom("size") -> TInt(Len(tab.objs))
    [] gla_item = TAtom("name") -> tab.name
    [] gla_item = TAtom("id") -> tab.id
    [] gla_item = TAtom("heir") -> IF tab.heir = NoHeir THEN TAtom("none") ELSE TPid(tab.heir[1])
    [] gla_item = TAtom("type") -> TAtom(tab.type)
    [] gla_item = TAtom("protection") -> TAtom(tab.prot)
    [] gla_item = TAtom("keypos") -> TInt(tab.keypos)
    [] gla_item = TAtom("named_table") -> Bool(IsAtom(t))
    [] OTHER -> NoneItem
\* Whoever asks about a table that others can see, or whether there is one,
\* uses it (h.uses). The owner's writes of a private table are no uses, so
\* its size is not for others (they may see what the model has no step for).
GlaInfo(self, t, gla_size, h, Val(_)) ==
  IF ~HasTab(h, t)
  THEN IF ~IsAtom(t) /\ ~Is(t, "e") THEN BadArg
       ELSE OkH(TAtom("undefined"), IF GlaSharedEts THEN GlaUsed(h) ELSE h)
  ELSE IF h.tabs[t].owner # self /\ ~GlaSharedEts THEN SharedEts
  ELSE IF h.tabs[t].owner # self /\ h.tabs[t].prot = "private" /\ gla_size THEN Err(Unsupported(-196))
  ELSE IF Val(h.tabs[t]) = NoneItem THEN MsUnknown
  ELSE OkH(Val(h.tabs[t]),
           IF GlaSharedEts /\ (h.tabs[t].owner # self \/ h.tabs[t].prot # "private") THEN GlaUsed(h) ELSE h)
EtsInfo2(self, t, gla_item, h) ==
  GlaInfo(self, t, gla_item = TAtom("size"), h, LAMBDA tab : EtsInfoItem(tab, t, gla_item))
EtsInfo1(self, t, h) ==
  LET gla_items == <<"owner", "size", "type", "protection", "keypos", "named_table", "name", "id", "heir">>
  IN  GlaInfo(self, t, TRUE, h, LAMBDA tab :
        TList([i \in 1..Len(gla_items) |-> TTup(<<TAtom(gla_items[i]), EtsInfoItem(tab, t, TAtom(gla_items[i]))>>)]))
\* whereis(Name): the reference of the table that has the name (the other
\* operations take it as they take the name, TabKey), or undefined. A look at
\* the name, like info/2.
EtsWhereis(self, name, h) ==
  IF ~IsAtom(name) THEN BadArg ELSE GlaInfo(self, name, FALSE, h, LAMBDA tab : tab.id)

\* ---- match specifications --------------------------------------------------
RECURSIVE MsMatch(_, _, _), MsMatchSeq(_, _, _), MsEval(_, _, _, _), MsEvalSeq(_, _, _, _, _),
          MsClauses(_, _), MsSelect(_, _, _), MsKeep(_, _, _, _), MsShort(_, _, _, _, _),
          MsVars(_, _)

\* The variables ('$n', as MsVar numbers them) in a pattern or an expression.
\* {const, X} quotes X only as an expression. In a head or inside a
\* tuple constructor {{...}}, the tuple's fields are visited separately.
MsVars(e, gla_expr) ==
  IF IsAtom(e) THEN (IF MsVar(e.a) > 0 THEN {MsVar(e.a)} ELSE {})
  ELSE IF IsTuple(e)
  THEN IF gla_expr /\ Len(e.t) = 2 /\ e.t[1] = TAtom("const") THEN {}
       ELSE IF gla_expr /\ Len(e.t) = 1 /\ IsTuple(e.t[1])
       THEN UNION {MsVars(e.t[1].t[i], TRUE) : i \in 1..Len(e.t[1].t)}
       ELSE UNION {MsVars(e.t[i], gla_expr) : i \in 1..Len(e.t)}
  ELSE IF IsList(e) THEN UNION {MsVars(e.l[i], gla_expr) : i \in 1..Len(e.l)}
  ELSE IF IsImp(e) THEN MsVars(e.it, gla_expr) \cup UNION {MsVars(e.il[i], gla_expr) : i \in 1..Len(e.il)}
  ELSE IF IsMap(e)
  THEN UNION {(IF gla_expr THEN MsVars(k, TRUE) ELSE {}) \cup MsVars(e.m[k], gla_expr) : k \in DOMAIN e.m}
  ELSE {}
\* A specification the BEAM compiles: clauses {head, guards, body}, and no
\* variable in a guard or a body that the head does not bind. (Another is
\* badarg, whatever is in the table.) A key of a map in the head is no
\* variable and no '_'; a tuple in a guard or a body is {{...}}, {const, X}
\* or a call of a function that match specifications have.
RECURSIVE GlaMsHeadOk(_), GlaMsExprOk(_)
GlaMsHeadOk(e) ==
  IF IsTuple(e) THEN \A i \in 1..Len(e.t) : GlaMsHeadOk(e.t[i])
  ELSE IF IsList(e) THEN \A i \in 1..Len(e.l) : GlaMsHeadOk(e.l[i])
  ELSE IF IsImp(e) THEN GlaMsHeadOk(e.it) /\ \A i \in 1..Len(e.il) : GlaMsHeadOk(e.il[i])
  ELSE IF IsMap(e)
  THEN \A k \in DOMAIN e.m : ~(IsAtom(k) /\ (k.a = "_" \/ MsVar(k.a) > 0)) /\ GlaMsHeadOk(e.m[k])
  ELSE TRUE
GlaMsExprOk(e) ==
  IF IsTuple(e)
  THEN IF Len(e.t) = 1 /\ IsTuple(e.t[1]) THEN \A i \in 1..Len(e.t[1].t) : GlaMsExprOk(e.t[1].t[i])
       ELSE IF Len(e.t) = 2 /\ e.t[1] = TAtom("const") THEN TRUE
       ELSE /\ Len(e.t) >= 1 /\ IsAtom(e.t[1]) /\ GlaMsFun(e.t[1].a, Len(e.t) - 1)
            /\ \A i \in 2..Len(e.t) : GlaMsExprOk(e.t[i])
  ELSE IF IsList(e) THEN \A i \in 1..Len(e.l) : GlaMsExprOk(e.l[i])
  ELSE IF IsImp(e) THEN GlaMsExprOk(e.it) /\ \A i \in 1..Len(e.il) : GlaMsExprOk(e.il[i])
  ELSE IF IsMap(e) THEN \A k \in DOMAIN e.m : GlaMsExprOk(k) /\ GlaMsExprOk(e.m[k])
  ELSE TRUE
MsSpecOk(ms) ==
  \A i \in 1..Len(ms) :
    /\ IsTup(ms[i], 3) /\ IsList(Elem(ms[i], 2)) /\ IsList(Elem(ms[i], 3))
    /\ Elem(ms[i], 3).l # <<>>
    /\ GlaMsHeadOk(Elem(ms[i], 1)) /\ GlaMsExprOk(Elem(ms[i], 2)) /\ GlaMsExprOk(Elem(ms[i], 3))
    /\ (MsVars(Elem(ms[i], 2), TRUE) \cup MsVars(Elem(ms[i], 3), TRUE)) \subseteq MsVars(Elem(ms[i], 1), FALSE)
\* What is left of a list after its first n elements.
MsRest(t, n) == IF IsList(t) THEN TList(SubSeq(t.l, n + 1, Len(t.l)))
                ELSE IF Len(t.il) = n THEN t.it
                ELSE TImp(SubSeq(t.il, n + 1, Len(t.il)), t.it)

MsNo == [ok |-> FALSE]
MsBind(b, n, t) ==
  IF n \in DOMAIN b THEN (IF b[n] = t THEN [ok |-> TRUE, b |-> b] ELSE MsNo)
  ELSE [ok |-> TRUE, b |-> [x \in DOMAIN b \cup {n} |-> IF x = n THEN t ELSE b[x]]]

\* Match pattern against term; b maps the numbers of bound '$n' to terms.
MsMatch(gla_pat, t, b) ==
  IF IsAtom(gla_pat) /\ gla_pat.a = "_" THEN [ok |-> TRUE, b |-> b]
  ELSE IF IsAtom(gla_pat) /\ MsVar(gla_pat.a) > 0 THEN MsBind(b, MsVar(gla_pat.a), t)
  ELSE IF IsTuple(gla_pat)
  THEN (IF IsTuple(t) /\ Len(gla_pat.t) = Len(t.t) THEN MsMatchSeq(gla_pat.t, t.t, b) ELSE MsNo)
  ELSE IF IsList(gla_pat)
  THEN (IF IsList(t) /\ Len(gla_pat.l) = Len(t.l) THEN MsMatchSeq(gla_pat.l, t.l, b) ELSE MsNo)
  \* [a, b | rest]
  ELSE IF IsImp(gla_pat)
  THEN (IF (IsList(t) /\ Len(t.l) >= Len(gla_pat.il)) \/ (IsImp(t) /\ Len(t.il) >= Len(gla_pat.il))
        THEN LET r == MsMatchSeq(gla_pat.il, IF IsList(t) THEN t.l ELSE t.il, b)
             IN  IF r.ok THEN MsMatch(gla_pat.it, MsRest(t, Len(gla_pat.il)), r.b) ELSE MsNo
        ELSE MsNo)
  \* a map pattern matches a map that has its keys, with values that match
  ELSE IF IsMap(gla_pat)
  THEN (IF IsMap(t) /\ DOMAIN gla_pat.m \subseteq DOMAIN t.m
        THEN LET ks == MapKeysSeq(gla_pat)
             IN  MsMatchSeq([i \in 1..Len(ks) |-> gla_pat.m[ks[i]]], [i \in 1..Len(ks) |-> t.m[ks[i]]], b)
        ELSE MsNo)
  ELSE IF gla_pat = t THEN [ok |-> TRUE, b |-> b] ELSE MsNo

MsMatchSeq(ps, gla_ts, b) ==   \* (ts may be longer: the rest is not looked at)
  IF ps = <<>> THEN [ok |-> TRUE, b |-> b]
  ELSE LET r == MsMatch(Head(ps), Head(gla_ts), b)
       IN  IF r.ok THEN MsMatchSeq(Tail(ps), Tail(gla_ts), r.b) ELSE MsNo

MsOp(op, a) ==
  CASE op = "=:=" /\ Len(a) = 2 -> Ok(Bool(a[1] = a[2]))
    [] op = "=/=" /\ Len(a) = 2 -> Ok(Bool(a[1] # a[2]))
    [] op = "==" /\ Len(a) = 2 -> BifEq(a[1], a[2])
    [] op = "/=" /\ Len(a) = 2 -> BifNe(a[1], a[2])
    [] op = "not" /\ Len(a) = 1 -> BifNot(a[1])
    [] op = "or" /\ Len(a) = 2 -> BifOr(a[1], a[2])
    [] op = "and" /\ Len(a) = 2 -> BifAnd(a[1], a[2])
    [] op = "<" /\ Len(a) = 2 -> BifLt(a[1], a[2])
    [] op = ">" /\ Len(a) = 2 -> BifGt(a[1], a[2])
    [] op = "=<" /\ Len(a) = 2 -> BifLe(a[1], a[2])
    [] op = ">=" /\ Len(a) = 2 -> BifGe(a[1], a[2])
    [] op = "+" /\ Len(a) = 2 -> BifAdd(a[1], a[2])
    [] op = "-" /\ Len(a) = 2 -> BifSub(a[1], a[2])
    [] op = "element" /\ Len(a) = 2 -> BifElement(a[1], a[2])
    [] op = "is_integer" /\ Len(a) = 1 -> BifIsInteger(a[1])
    [] op = "is_atom" /\ Len(a) = 1 -> BifIsAtom(a[1])
    [] op = "is_tuple" /\ Len(a) = 1 -> BifIsTuple(a[1])
    [] op = "is_list" /\ Len(a) = 1 -> BifIsList(a[1])
    [] op = "is_pid" /\ Len(a) = 1 -> BifIsPid(a[1])
    [] OTHER -> MsUnknown

\* andalso / orelse: operands left to right, stopping at the first that
\* decides the result (`stop`), so a later operand that would fail is never
\* evaluated. The last operand's value is the result as it is.
MsShort(gla_shortCircuitValue, gla_es, b, obj, gla_body) ==
  LET r == MsEval(Head(gla_es), b, obj, gla_body)
  IN  IF Len(gla_es) = 1 \/ ~r.ok THEN r
      ELSE IF r.v = gla_shortCircuitValue THEN r
      ELSE IF ~IsBool(r.v) THEN BadArg
      ELSE MsShort(gla_shortCircuitValue, Tail(gla_es), b, obj, gla_body)

\* '$$': the values of all the variables, in the order of their numbers
RECURSIVE MsAll(_, _)
MsAll(b, S) == IF S = {} THEN <<>>
               ELSE LET n == CHOOSE n \in S : \A m \in S : n <= m
                    IN  <<b[n]>> \o MsAll(b, S \ {n})

\* A guard or body expression. In a body (gla_body) the value of a call that
\* fails is 'EXIT', wherever it stands; a guard with one fails.
GlaMsExit(r, gla_body) == IF ~gla_body \/ r.ok \/ Uncatchable(r.v) THEN r ELSE Ok(TAtom("EXIT"))
MsEval(e, b, obj, gla_body) ==
  IF IsAtom(e)
  THEN IF e.a = "$_" THEN Ok(obj)
       ELSE IF e.a = "$$" THEN Ok(TList(MsAll(b, DOMAIN b)))
       ELSE IF MsVar(e.a) > 0
       THEN (IF MsVar(e.a) \in DOMAIN b THEN Ok(b[MsVar(e.a)]) ELSE BadArg)
       ELSE Ok(e)
  ELSE IF IsTuple(e)
  THEN IF Len(e.t) = 1 /\ IsTuple(e.t[1])           \* {{a, b}} builds the tuple {a, b}
       THEN LET r == MsEvalSeq(e.t[1].t, b, obj, <<>>, gla_body) IN IF r.ok THEN Ok(TTup(r.v)) ELSE r
       ELSE IF Len(e.t) = 2 /\ e.t[1] = TAtom("const") THEN Ok(e.t[2])
       ELSE IF Len(e.t) >= 2 /\ e.t[1] = TAtom("andalso") THEN GlaMsExit(MsShort(False, Tail(e.t), b, obj, gla_body), gla_body)
       ELSE IF Len(e.t) >= 2 /\ e.t[1] = TAtom("orelse") THEN GlaMsExit(MsShort(True, Tail(e.t), b, obj, gla_body), gla_body)
       ELSE IF Len(e.t) >= 1 /\ IsAtom(e.t[1])
       THEN LET r == MsEvalSeq(Tail(e.t), b, obj, <<>>, gla_body) IN IF r.ok THEN GlaMsExit(MsOp(e.t[1].a, r.v), gla_body) ELSE r
       ELSE BadArg
  ELSE IF IsList(e)
  THEN LET r == MsEvalSeq(e.l, b, obj, <<>>, gla_body) IN IF r.ok THEN Ok(TList(r.v)) ELSE r
  ELSE IF IsImp(e)
  THEN LET gla_head == MsEval(Hd(e), b, obj, gla_body)
           gla_tail == MsEval(Tl(e), b, obj, gla_body)
       IN IF ~gla_head.ok THEN gla_head ELSE IF ~gla_tail.ok THEN gla_tail ELSE BifCons(gla_head.v, gla_tail.v)
  \* a map: its keys and its values are expressions
  ELSE IF IsMap(e)
  THEN LET ks == MapKeysSeq(e)
           gla_rk == MsEvalSeq(ks, b, obj, <<>>, gla_body)
           gla_rv == MsEvalSeq([i \in 1..Len(ks) |-> e.m[ks[i]]], b, obj, <<>>, gla_body)
       IN  IF ~gla_rk.ok THEN gla_rk ELSE IF ~gla_rv.ok THEN gla_rv
           ELSE PairsToMap([i \in 1..Len(ks) |-> TTup(<<gla_rk.v[i], gla_rv.v[i]>>)], EmptyMap)
  ELSE Ok(e)

MsEvalSeq(gla_es, b, obj, done, gla_body) ==
  IF gla_es = <<>> THEN Ok(done)
  ELSE LET r == MsEval(Head(gla_es), b, obj, gla_body)
       IN  IF r.ok THEN MsEvalSeq(Tail(gla_es), b, obj, Append(done, r.v), gla_body) ELSE r

\* First clause {pattern, guards, body} that accepts obj:
\* [ok, m |-> matched?, v |-> result], or [ok |-> FALSE, v |-> reason].
MsClauses(gla_cs, obj) ==
  IF gla_cs = <<>> THEN [ok |-> TRUE, m |-> FALSE]
  ELSE LET c == Head(gla_cs)
       IN  IF ~IsTup(c, 3) \/ ~IsList(Elem(c, 2)) \/ ~IsList(Elem(c, 3)) \/ Elem(c, 3).l = <<>>
           THEN BadArg
           ELSE LET gla_mt == MsMatch(Elem(c, 1), obj, <<>>)
                IN  IF ~gla_mt.ok THEN MsClauses(Tail(gla_cs), obj)
                    ELSE LET g == MsEvalSeq(Elem(c, 2).l, gla_mt.b, obj, <<>>, FALSE)
                         \* a guard that fails rejects the object, but leaving
                         \* the model's integer range is not a failure
                         IN  IF ~g.ok /\ (IsUnsupported(g.v) \/ g.v = IntOverflow) THEN g
                             ELSE IF g.ok /\ (\A i \in 1..Len(g.v) : g.v[i] = True)
                             THEN LET gla_clauseBody == Elem(c, 3).l
                                      gla_rs == [i \in 1..Len(gla_clauseBody) |-> MsEval(gla_clauseBody[i], gla_mt.b, obj, TRUE)]
                                      gla_unsupported == {i \in DOMAIN gla_rs : ~gla_rs[i].ok /\ Uncatchable(gla_rs[i].v)}
                                      last == gla_rs[Len(gla_clauseBody)]
                                  IN IF gla_unsupported # {} THEN gla_rs[CHOOSE i \in gla_unsupported : TRUE]
                                     ELSE [ok |-> TRUE, m |-> TRUE, v |-> IF last.ok THEN last.v ELSE TAtom("EXIT")]
                             ELSE MsClauses(Tail(gla_cs), obj)

MsSelect(objs, ms, gla_acc) ==
  IF objs = <<>> THEN Ok(gla_acc)
  ELSE LET r == MsClauses(ms, Head(objs))
       IN  IF ~r.ok THEN r
           ELSE MsSelect(Tail(objs), ms, IF r.m THEN Append(gla_acc, r.v) ELSE gla_acc)

\* select_delete: keep what the specification does not answer `true` for.
MsKeep(objs, ms, kept, n) ==
  IF objs = <<>> THEN Ok(<<kept, n>>)
  ELSE LET r == MsClauses(ms, Head(objs))
       IN  IF ~r.ok THEN r
           ELSE IF r.m /\ r.v = True THEN MsKeep(Tail(objs), ms, kept, n + 1)
           ELSE MsKeep(Tail(objs), ms, Append(kept, Head(objs)), n)

EtsMatchObject(self, t, gla_pat, h) ==
  WithTab(self, t, h, LAMBDA tab :
    IF ~GlaMsHeadOk(gla_pat) THEN BadArg
    ELSE OkH(TList(SelectSeq(tab.objs, LAMBDA o : MsMatch(gla_pat, o, <<>>).ok)), h))

EtsSelect2(self, t, ms, h) ==
  WithTab(self, t, h, LAMBDA tab :
    IF ~IsList(ms) THEN BadArg
    ELSE IF ~MsSpecOk(ms.l) THEN BadArg
    ELSE LET r == MsSelect(tab.objs, ms.l, <<>>) IN IF r.ok THEN OkH(TList(r.v), h) ELSE r)

\* select/3 and select/1: batches of `limit` results. The continuation of an
\* ordered_set holds the last key that was handed out, and the next batch is
\* what is in the table after it then. That of another table holds the rows
\* that were handed out and those that were not: when the latter are not what
\* the specification finds now (but for what was handed out), the next batch
\* depends on the BEAM's order of the rows, and the check stops.
\* The continuation itself is a BEAM term. Use a reserved ETS reference
\* for its tag: real table ids start at zero, and an ordinary reference
\* has a different field. A tuple made from atoms cannot pass for one.
GlaSelectTag(id) == [e |-> <<id.e[1], -1 - id.e[2]>>]
\* the rows that a specification takes, each with its result
RECURSIVE GlaMsHits(_, _, _)
GlaMsHits(objs, ms, gla_done) ==
  IF objs = <<>> THEN Ok(gla_done)
  ELSE LET r == MsClauses(ms, Head(objs))
       IN  IF ~r.ok THEN r
           ELSE GlaMsHits(Tail(objs), ms, IF r.m THEN Append(gla_done, <<Head(objs), r.v>>) ELSE gla_done)
GlaRows(hits) == [i \in 1..Len(hits) |-> hits[i][1]]
\* ERTS can finish a full batch without a continuation when it looked
\* up specific keys. A map pattern can also match maps with extra keys.
RECURSIVE GlaMsBound(_)
GlaMsBound(k) ==
  IF IsAtom(k) THEN k.a # "_" /\ MsVar(k.a) = 0
  ELSE IF IsTuple(k) THEN \A i \in 1..Len(k.t) : GlaMsBound(k.t[i])
  ELSE IF IsList(k) THEN \A i \in 1..Len(k.l) : GlaMsBound(k.l[i])
  ELSE IF IsImp(k) THEN GlaMsBound(k.it) /\ \A i \in 1..Len(k.il) : GlaMsBound(k.il[i])
  ELSE ~IsMap(k)
GlaBoundKeys(tab, ms) ==
  LET gla_heads == {Elem(ms[i], 1) : i \in 1..Len(ms)}
      keys == {KeyOf(tab, o) : o \in {o \in gla_heads : IsObj(tab, o)}}
  IN  /\ \A o \in gla_heads : ~IsAtom(o) \/ GlaMsBound(o)
      /\ \A k \in keys : GlaMsBound(k)
      \* An ordered_set scans a range unless all the keys agree.
      /\ tab.type # "ordered_set" \/ \A k \in keys : TermEqv(k, CHOOSE x \in keys : TRUE)
\* A scan of a hash table ends with a full batch if a matching key
\* occupies the last bucket. Otherwise it gives a continuation that
\* returns EndOfTable. Do not guess the hash of an atom in the VM.
\* Keep the constraints from earlier scans of this table: no key in
\* "none" is in the last bucket, and at least one key in each set in
\* "some" is. This also covers a batch split over calls of select/1.
GlaHashBatch(tab, t, rows, more, done, h) ==
  LET keys == {KeyOf(tab, rows[i]) : i \in 1..Len(rows)}
      known == IF "gla_bucket" \in DOMAIN tab THEN tab.gla_bucket ELSE [none |-> {}, some |-> {}]
      gla_absent == known.none \cup keys
  IN IF keys \subseteq known.none THEN OkH(more, h)
     ELSE IF \E ks \in known.some : ks \subseteq gla_absent THEN OkH(done, h)
     ELSE [ok |-> TRUE, v |-> more, h |-> h, gla_end |-> done, table |-> t,
           missed |-> [known EXCEPT !.none = gla_absent],
           found |-> [known EXCEPT !.some = @ \cup {keys}]]
GlaSelectBatch(tab, t, ms, n, gla_out, hits, h) ==
  LET gla_vals == TList([i \in 1..(IF n < Len(hits) THEN n ELSE Len(hits)) |-> hits[i][2]])
      done == TTup(<<gla_vals, EndOfTable>>)
      gla_handed == gla_out \o GlaRows(SubSeq(hits, 1, n))
      rest == GlaRows(SubSeq(hits, n + 1, Len(hits)))
      cont == TTup(<<GlaSelectTag(tab.id), t, tab.id, TList(ms), TInt(n)>> \o
                   IF tab.type = "ordered_set" THEN <<KeyOf(tab, hits[n][1])>>
                   ELSE <<TList(gla_handed), TList(rest)>>)
      more == TTup(<<gla_vals, cont>>)
  IN  IF hits = <<>> THEN OkH(EndOfTable, h)
      ELSE IF Len(hits) < n \/ (Len(hits) = n /\ GlaBoundKeys(tab, ms))
      THEN OkH(done, h)
      ELSE IF GlaBothBatches /\ Len(hits) = n /\ tab.type # "ordered_set"
      THEN GlaHashBatch(tab, t, gla_handed, more, done, h)
      ELSE OkH(more, h)

\* The choice of result and what is learned about the table are atomic.
GlaSelectStep(r, k, env, h, loc) ==
  LET gla_resume(v, hp) == OYield(k, ("gla_choice" :> v) @@ env, hp, loc)
      gla_remember(gla_facts) == SetTab(h, r.table, ("gla_bucket" :> gla_facts) @@ h.tabs[r.table])
  IN IF "gla_end" \notin DOMAIN r THEN gla_resume(r.v, h)
     ELSE [tag |-> "batch", loc |-> loc, h |-> h,
           options |-> {gla_resume(r.v, gla_remember(r.missed)), gla_resume(r.gla_end, gla_remember(r.found))}]
GlaPlainBatch(r) == IF "gla_end" \in DOMAIN r THEN Err(Unsupported(-218)) ELSE r

\* the rows found now that were not handed out: a row of a set that was
\* replaced stays where it was
GlaNotOut(tab, gla_out, rows) ==
  IF tab.type = "duplicate_bag"
  THEN IF SubSeq(rows, 1, Len(gla_out)) = gla_out THEN SubSeq(rows, Len(gla_out) + 1, Len(rows)) ELSE rows
  ELSE SelectSeq(rows, LAMBDA o : \A i \in 1..Len(gla_out) :
         IF tab.type = "set" THEN KeyOf(tab, gla_out[i]) # KeyOf(tab, o) ELSE gla_out[i] # o)
EtsSelect3(self, t, ms, limit, h) ==
  IF ~IsInt(limit) \/ limit.i < 1 THEN BadArg
  ELSE WithTab(self, t, h, LAMBDA tab :
    IF ~IsList(ms) THEN BadArg
    ELSE IF ~MsSpecOk(ms.l) THEN BadArg
    ELSE LET r == GlaMsHits(tab.objs, ms.l, <<>>)
         IN  IF r.ok THEN GlaSelectBatch(tab, t, ms.l, limit.i, <<>>, r.v, h) ELSE r)
EtsSelect1(self, cont, h) ==
  IF cont = EndOfTable THEN OkH(TAtom("$end_of_table"), h)
  ELSE IF IsTuple(cont) /\ Len(cont.t) \in {6, 7}
          /\ Is(Elem(cont, 3), "e") /\ Elem(cont, 3).e[2] >= 0 /\ Elem(cont, 1) = GlaSelectTag(Elem(cont, 3))
          /\ IsList(Elem(cont, 4)) /\ IsInt(Elem(cont, 5)) /\ Elem(cont, 5).i > 0
  THEN WithTab(self, Elem(cont, 2), h, LAMBDA tab :
         LET ms == Elem(cont, 4).l
             n == Elem(cont, 5).i
         IN  IF tab.id # Elem(cont, 3) \/ ~MsSpecOk(ms) THEN BadArg
             ELSE IF tab.type = "ordered_set" /\ Len(cont.t) # 6 THEN BadArg
             ELSE IF tab.type # "ordered_set" /\ ~(Len(cont.t) = 7 /\ IsList(Elem(cont, 6)) /\ IsList(Elem(cont, 7))) THEN BadArg
             ELSE IF tab.type = "ordered_set"
             THEN LET r == GlaMsHits(SelectSeq(tab.objs, LAMBDA o : TermLess(Elem(cont, 6), KeyOf(tab, o))), ms, <<>>)
                  IN  IF r.ok THEN GlaSelectBatch(tab, Elem(cont, 2), ms, n, <<>>, r.v, h) ELSE r
             ELSE LET r == GlaMsHits(tab.objs, ms, <<>>)
                      gla_out == Elem(cont, 6).l
                      gla_rest == Elem(cont, 7).l
                  IN  IF ~r.ok THEN r
                      ELSE IF GlaNotOut(tab, gla_out, GlaRows(r.v)) # gla_rest THEN Err(Unsupported(-195))
                      ELSE GlaSelectBatch(tab, Elem(cont, 2), ms, n, gla_out, GlaMsHits(gla_rest, ms, <<>>).v, h))
  ELSE BadArg

EtsSelectDelete(self, t, ms, h) ==
  WithTabW(self, t, h, LAMBDA tab :
    IF ~IsList(ms) THEN BadArg
    ELSE IF ~MsSpecOk(ms.l) THEN BadArg
    ELSE LET r == MsKeep(tab.objs, ms.l, <<>>, 0)
         IN  IF r.ok THEN OkH(TInt(r.v[2]), SetTab(h, t, [tab EXCEPT !.objs = r.v[1]])) ELSE r)

\* ---- a few more list operations -------------------------------------------
EnumWithIndex(gla_en) ==
  WithSeq(gla_en, LAMBDA s : Ok(TList([i \in 1..Len(s) |-> TTup(<<s[i], TInt(i - 1)>>)])))
ListsDuplicate(n, x) ==
  IF IsInt(n) /\ n.i >= 0 THEN Ok(TList([i \in 1..n.i |-> x])) ELSE Err(TAtom("function_clause"))

RECURSIVE RejectSeq(_, _, _, _, _)
RejectSeq(self, s, f, done, h) ==
  IF s = <<>> THEN OkH(TList(done), h)
  ELSE CHOOSE gla_c \in {(IF ~r.ok THEN r
           ELSE RejectSeq(self, Tail(s), f,
                          IF Truthy(r.v) THEN done ELSE Append(done, Head(s)), r.h)) :
                         r \in {ApplyFun(self, f, <<Head(s)>>, h)}} : TRUE
EnumReject(self, gla_en, f, h) == WithSeq(gla_en, LAMBDA s : RejectSeq(self, s, f, <<>>, h))
