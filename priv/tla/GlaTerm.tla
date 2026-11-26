------------------------------ MODULE GlaTerm ------------------------------
(* BEAM terms as tagged records, the pure BIFs over them, and the outcome  *)
(* records that compiled code hands to the kernel.                         *)
(*                                                                         *)
(* Emitted code never writes the records literally; it goes through the    *)
(* constructors below, so the representation can change in one place.      *)
EXTENDS Integers, Sequences, FiniteSets, TLC

CONSTANTS MinInt, MaxInt     \* integer bounds; going beyond is "inconclusive"

-----------------------------------------------------------------------------
(* Constructors.                                                           *)
(* A term is a record with ONE field, named after its type. Two terms of   *)
(* different types then differ in their field name, and TLC decides that   *)
(* without comparing the payloads. (With two fields, tag and value, TLC    *)
(* may compare the values first and stop with a type error.)               *)
TInt(n)    == [i |-> n]
TAtom(s)   == [a |-> s]
TTup(s)    == [t |-> s]
TList(s)   == [l |-> s]
TMap(f)    == [m |-> f]
TPid(p)    == [p |-> p]
TRef(p, n) == [r |-> <<p, n>>]
TBin(s)    == [b |-> s]
(* A closure: which fn it is, its arity, and the values it captured. *)
TFun(id, arity, caps) == [f |-> <<id, arity, caps>>]

Nil    == TList(<<>>)
True   == TAtom("true")
False  == TAtom("false")
Bool(b) == IF b THEN True ELSE False

(* Results of pure evaluation: a value or an Erlang error reason. *)
Ok(v)  == [ok |-> TRUE,  v |-> v]
Err(r) == [ok |-> FALSE, v |-> r]

(* Code that can change the process's private ETS tables (closures,        *)
(* recursive functions, ETS calls) also returns the heap.                  *)
OkH(v, h) == [ok |-> TRUE, v |-> v, h |-> h]
EmptyHeap == [next |-> 0, tabs |-> <<>>, pd |-> <<>>]

(* An error also has a class (error, exit, throw) and the heap as it was   *)
(* when it was raised. Operators of the library return Err(reason), which  *)
(* is an error of class error raised with the heap unchanged.              *)
ErrC(c, r, h)  == [ok |-> FALSE, v |-> r, c |-> c, h |-> h]
ErrClass(x)    == IF "c" \in DOMAIN x THEN x.c ELSE TAtom("error")
ErrHeap(x, h)  == IF "h" \in DOMAIN x THEN x.h ELSE h
(* The exit reason of a process that does not catch it. *)
ExitReason(c, r) == IF c = TAtom("throw") THEN TTup(<<TAtom("nocatch"), r>>) ELSE r
(* What a handler gets in place of the stack trace: enough to raise the    *)
(* same class again.                                                       *)
TraceFor(x)    == TTup(<<TAtom("$gla_trace"), ErrClass(x)>>)

IntOverflow == TAtom("$gla_int_overflow")
InRange(n)  == IF n < MinInt \/ n > MaxInt THEN Err(IntOverflow) ELSE Ok(TInt(n))

-----------------------------------------------------------------------------
(* Tests and accessors, used by compiled pattern matching *)
Is(x, tag)  == DOMAIN x = {tag}
IsInt(x)    == Is(x, "i")
IsAtom(x)   == Is(x, "a")
IsTuple(x)  == Is(x, "t")
IsTup(x, n) == Is(x, "t") /\ Len(x.t) = n
IsList(x)   == Is(x, "l")
IsCons(x)   == Is(x, "l") /\ Len(x.l) > 0
IsMap(x)    == Is(x, "m")
IsPid(x)    == Is(x, "p")
IsRef(x)    == Is(x, "r")
IsFun(x)    == Is(x, "f")
IsBool(x)   == Is(x, "a") /\ x.a \in {"true", "false"}
Elem(x, n)  == x.t[n]
Hd(x)       == Head(x.l)
Tl(x)       == TList(Tail(x.l))
HasKey(x, k) == k \in DOMAIN x.m
MapGet(x, k) == x.m[k]
IntOf(x)    == x.i
PidOf(x)    == x.p
RefOf(x)    == x.r
AtomIs(x, s) == Is(x, "a") /\ x.a = s

(* An error inside a guard makes the guard false. Running out of the       *)
(* model's integer range is not an Erlang error: it must stop the check.   *)
Unsupported(id) == TTup(<<TAtom("$gla_unsupported"), TInt(id)>>)
IsUnsupported(r) == Is(r, "t") /\ Len(r.t) = 2 /\ r.t[1] = TAtom("$gla_unsupported")
TraceClass(t)  == IF Is(t, "t") /\ Len(t.t) = 2 /\ t.t[1] = TAtom("$gla_trace")
                  THEN t.t[2] ELSE TAtom("error")
(* The model's own stops are not Erlang errors: no try catches them. *)
Uncatchable(r) == r = IntOverflow \/ IsUnsupported(r)
(* The struct of a built-in exception made from a message (or, for other   *)
(* arguments, from the argument as given).                                 *)
ExceptionOf(mod, arg) ==
  Ok(TMap([k \in {TAtom("__struct__"), TAtom("__exception__"), TAtom("message")} |->
             IF k = TAtom("__struct__") THEN mod
             ELSE IF k = TAtom("__exception__") THEN True
             ELSE arg]))
Exc(mod, msg) == TMap([k \in {TAtom("__struct__"), TAtom("__exception__"), TAtom("message")} |->
                        IF k = TAtom("__struct__") THEN TAtom(mod)
                        ELSE IF k = TAtom("__exception__") THEN True ELSE TBin(msg)])
(* Exception.normalize/3 for the reasons the model raises itself. *)
ExcNormalize(kind, x) ==
  IF kind # TAtom("error") THEN Ok(x)
  ELSE IF Is(x, "m") /\ TAtom("__exception__") \in DOMAIN x.m THEN Ok(x)
  ELSE IF x = TAtom("badarg") THEN Ok(Exc("Elixir.ArgumentError", "argument error"))
  ELSE IF x = TAtom("badarith")
  THEN Ok(Exc("Elixir.ArithmeticError", "bad argument in arithmetic expression"))
  ELSE Ok(TMap([k \in {TAtom("__struct__"), TAtom("__exception__"), TAtom("original"),
                       TAtom("reason")} |->
                  IF k = TAtom("__struct__") THEN TAtom("Elixir.ErlangError")
                  ELSE IF k = TAtom("__exception__") THEN True
                  ELSE IF k = TAtom("original") THEN x ELSE TAtom("nil")]))
(* Strings: values with equality and concatenation. *)
RECURSIVE CatSeq(_)
CatSeq(s) == IF s = <<>> THEN "" ELSE Head(s).b \o CatSeq(Tail(s))
BinCat(parts) == IF \A i \in 1..Len(parts) : Is(parts[i], "b") THEN Ok(TBin(CatSeq(parts)))
                 ELSE Err(TAtom("badarg"))
\* iolist_to_binary for what is made of strings: a string, or a list of
\* such (nested as deep as it likes). A byte in it needs strings as bytes.
RECURSIVE IoText(_)
IoOk(x) == Is(x, "b") \/ (IsList(x) /\ \A i \in 1..Len(x.l) : Is(x.l[i], "b") \/ IsList(x.l[i]))
IoText(x) == IF Is(x, "b") THEN x.b
             ELSE IF x.l = <<>> THEN ""
             ELSE IoText(x.l[1]) \o IoText(TList(Tail(x.l)))
RECURSIVE IoDeepOk(_)
IoDeepOk(x) == Is(x, "b") \/ (IsList(x) /\ \A i \in 1..Len(x.l) : IoDeepOk(x.l[i]))
IoToBin(x) == IF IoDeepOk(x) THEN Ok(TBin(IoText(x)))
              ELSE IF IsList(x) \/ Is(x, "b") THEN Err(Unsupported(-4))
              ELSE Err(TAtom("badarg"))
\* orelse / andalso called as functions: the second argument is a value
BifOrElse(a, b)  == IF a = True THEN Ok(True) ELSE IF a = False THEN Ok(b)
                    ELSE Err(TTup(<<TAtom("badarg"), a>>))
BifAndAlso(a, b) == IF a = False THEN Ok(False) ELSE IF a = True THEN Ok(b)
                    ELSE Err(TTup(<<TAtom("badarg"), a>>))
\* the arguments of apply/2,3 as a sequence
ArgList(x) == IF IsList(x) THEN Ok(x) ELSE Err(TAtom("badarg"))

StrOf(x) == IF Is(x, "b") THEN Ok(x)
            ELSE IF x = TAtom("nil") THEN Ok(TBin(""))
            ELSE IF Is(x, "a") THEN Ok(TBin(x.a))
            ELSE IF Is(x, "i") THEN Ok(TBin(ToString(x.i)))
            ELSE Err(Unsupported(-3))
IntToBin(x)  == IF Is(x, "i") THEN Ok(TBin(ToString(x.i))) ELSE Err(TAtom("badarg"))
AtomToBin(x) == IF Is(x, "a") THEN Ok(TBin(x.a)) ELSE Err(TAtom("badarg"))
BinToAtom(x) == IF Is(x, "b") THEN Ok(TAtom(x.b)) ELSE Err(TAtom("badarg"))
Inspect(x) == Ok(TBin("#inspect<" \o ToString(x) \o ">"))
UtilsRaise(x) == IF Is(x, "b") THEN Ok(Exc("Elixir.RuntimeError", x.b)) ELSE Ok(x)
GuardErr(r) == IF r = IntOverflow
               THEN Assert(FALSE, "GLA_OVERFLOW integer bound exceeded inside a guard")
               ELSE IF IsUnsupported(r)
               THEN Assert(FALSE, "GLA_UNSUPPORTED code reached inside a guard")
               ELSE FALSE

-----------------------------------------------------------------------------
(* BIFs. Each returns Ok(term) or Err(reason). *)
BifAdd(a, b) == IF IsInt(a) /\ IsInt(b) THEN InRange(a.i + b.i) ELSE Err(TAtom("badarith"))
BifSub(a, b) == IF IsInt(a) /\ IsInt(b) THEN InRange(a.i - b.i) ELSE Err(TAtom("badarith"))
BifMul(a, b) == IF IsInt(a) /\ IsInt(b) THEN InRange(a.i * b.i) ELSE Err(TAtom("badarith"))
BifDiv(a, b) == IF IsInt(a) /\ IsInt(b) /\ b.i # 0
                THEN InRange(IF (a.i >= 0) = (b.i > 0)
                             THEN a.i \div b.i
                             ELSE -((-a.i) \div b.i))
                ELSE Err(TAtom("badarith"))
BifNeg(a)    == IF IsInt(a) THEN InRange(-a.i) ELSE Err(TAtom("badarith"))

(* =:= and ==. They coincide because floats are not modelled. *)
BifEq(a, b)  == Ok(Bool(a = b))
BifNe(a, b)  == Ok(Bool(a # b))

BifNot(a)    == IF IsBool(a) THEN Ok(Bool(a = False)) ELSE Err(TAtom("badarg"))
BifAnd(a, b) == IF IsBool(a) /\ IsBool(b) THEN Ok(Bool(a = True /\ b = True)) ELSE Err(TAtom("badarg"))
BifOr(a, b)  == IF IsBool(a) /\ IsBool(b) THEN Ok(Bool(a = True \/ b = True)) ELSE Err(TAtom("badarg"))

BifIsInteger(a) == Ok(Bool(IsInt(a)))
BifIsAtom(a)    == Ok(Bool(IsAtom(a)))
BifIsBoolean(a) == Ok(Bool(IsBool(a)))
BifIsTuple(a)   == Ok(Bool(IsTuple(a)))
BifIsList(a)    == Ok(Bool(IsList(a)))
BifIsMap(a)     == Ok(Bool(IsMap(a)))
BifIsPid(a)     == Ok(Bool(IsPid(a)))
BifIsBinary(a)  == Ok(Bool(Is(a, "b")))      \* binaries are whole strings here
BifIsReference(a) == Ok(Bool(IsRef(a)))
BifIsFunction(a) == Ok(Bool(IsFun(a)))
BifIsFunction2(a, n) == Ok(Bool(IsFun(a) /\ IsInt(n) /\ a.f[2] = n.i))

BifElement(i, x) == IF IsInt(i) /\ IsTuple(x) /\ i.i >= 1 /\ i.i <= Len(x.t)
                    THEN Ok(x.t[i.i]) ELSE Err(TAtom("badarg"))
BifSetElement(i, x, v) == IF IsInt(i) /\ IsTuple(x) /\ i.i >= 1 /\ i.i <= Len(x.t)
                          THEN Ok(TTup([x.t EXCEPT ![i.i] = v])) ELSE Err(TAtom("badarg"))
BifRem(a, b)     == IF IsInt(a) /\ IsInt(b) /\ b.i # 0
                    THEN LET m == (IF a.i < 0 THEN 0 - a.i ELSE a.i) % (IF b.i < 0 THEN 0 - b.i ELSE b.i)
                         IN  Ok(TInt(IF a.i < 0 THEN 0 - m ELSE m))
                    ELSE Err(TAtom("badarith"))
BifAbs(a)        == IF IsInt(a) THEN InRange(IF a.i < 0 THEN 0 - a.i ELSE a.i) ELSE Err(TAtom("badarg"))
BifListToTuple(x) == IF IsList(x) THEN Ok(TTup(x.l)) ELSE Err(TAtom("badarg"))
BifTupleToList(x) == IF IsTuple(x) THEN Ok(TList(x.t)) ELSE Err(TAtom("badarg"))
BifIsRecord(x, tag, n) == Ok(Bool(IsTuple(x) /\ IsInt(n) /\ Len(x.t) = n.i /\ n.i >= 1 /\ x.t[1] = tag))
BifTupleSize(x)  == IF IsTuple(x) THEN Ok(TInt(Len(x.t))) ELSE Err(TAtom("badarg"))
BifHd(x)         == IF IsCons(x) THEN Ok(Hd(x)) ELSE Err(TAtom("badarg"))
BifTl(x)         == IF IsCons(x) THEN Ok(Tl(x)) ELSE Err(TAtom("badarg"))
BifLength(x)     == IF IsList(x) THEN Ok(TInt(Len(x.l))) ELSE Err(TAtom("badarg"))
BifCons(h, x)    == IF IsList(x) THEN Ok(TList(<<h>> \o x.l))
                    ELSE Err(TAtom("$gla_improper_list"))

(* Maps as finite functions from terms to terms. *)
EmptyMap == TMap(<<>>)
MapPutRaw(m, k, v) == TMap([x \in (DOMAIN m.m) \cup {k} |-> IF x = k THEN v ELSE m.m[x]])
BifMapPut(k, v, m) == IF IsMap(m) THEN Ok(MapPutRaw(m, k, v))
                      ELSE Err(TTup(<<TAtom("badmap"), m>>))
BifMapUpdate(k, v, m) == IF ~IsMap(m) THEN Err(TTup(<<TAtom("badmap"), m>>))
                         ELSE IF ~HasKey(m, k) THEN Err(TTup(<<TAtom("badkey"), k>>))
                         ELSE Ok(MapPutRaw(m, k, v))
BifMapGet(k, m) == IF ~IsMap(m) THEN Err(TTup(<<TAtom("badmap"), m>>))
                   ELSE IF ~HasKey(m, k) THEN Err(TTup(<<TAtom("badkey"), k>>))
                   ELSE Ok(m.m[k])
BifIsMapKey(k, m) == IF IsMap(m) THEN Ok(Bool(HasKey(m, k)))
                     ELSE Err(TTup(<<TAtom("badmap"), m>>))
BifMapSize(m) == IF IsMap(m) THEN Ok(TInt(Cardinality(DOMAIN m.m)))
                 ELSE Err(TTup(<<TAtom("badmap"), m>>))
RECURSIVE MapFromPairs(_)
MapFromPairs(ps) == IF ps = <<>> THEN EmptyMap
                    ELSE MapPutRaw(MapFromPairs(Tail(ps)), Head(ps)[1], Head(ps)[2])

-----------------------------------------------------------------------------
(* Outcomes: what one step of compiled code asks the kernel to do.         *)
(* Every outcome is at most one enqueue (see HLD 4.3).                     *)
(*   k    the segment that continues afterwards                            *)
(*   env  the live variables of that segment                               *)
(*   h    the process's heap (its private ETS tables) after the step       *)
(*   loc  "file:line" for the trace                                        *)
ORet(v, h, loc)                 == [tag |-> "ret",  val |-> v, h |-> h, loc |-> loc]
OExit(r, loc)                   == [tag |-> "exit", reason |-> r, loc |-> loc]
\* an exit that leaves a heap behind (tables go to their heirs)
OExitH(r, h, loc)               == [tag |-> "exit", reason |-> r, loc |-> loc, h |-> h]
\* an exception nobody caught in the code that raised it: class and reason
\* are kept, for a handler further up the stack of return frames
ORaise(c, r, h, loc)            == [tag |-> "exit", reason |-> ExitReason(c, r), class |-> c,
                                    raw |-> r, loc |-> loc, h |-> h]
\* The outcome of code called through a return frame: when that code
\* returns (ORet), segment k continues with environment env and the value.
Push(o, k, env) ==
  [x \in DOMAIN o \cup {"push"} |->
     IF x = "push"
     THEN (IF "push" \in DOMAIN o THEN Append(o.push, [k |-> k, env |-> env])
           ELSE <<[k |-> k, env |-> env]>>)
     ELSE o[x]]
\* the result of code without effects, as an outcome
AsOutcome(r, h, loc) == IF r.ok THEN ORet(r.v, r.h, loc)
                        ELSE ORaise(ErrClass(r), r.v, ErrHeap(r, h), loc)
\* nothing but the end of a step: what follows is a step of its own
OYield(k, env, h, loc)          == [tag |-> "yield", k |-> k, env |-> env, h |-> h, loc |-> loc]
\* tmo: the call's timeout; mfa: what the exit reason of a failed call
\* names, {Module, call, Args}
OCallT(to, req, tmo, mfa, k, env, h, loc) ==
  [tag |-> "call", to |-> to, req |-> req, tmo |-> tmo, mfa |-> mfa,
   k |-> k, env |-> env, h |-> h, loc |-> loc]
OCall(to, req, k, env, h, loc)  ==
  OCallT(to, req, TAtom("infinity"), TAtom("call"), k, env, h, loc)
OCast(to, req, k, env, h, loc)  == [tag |-> "cast", to |-> to, req |-> req,
                                    k |-> k, env |-> env, h |-> h, loc |-> loc]
OSend(to, msg, k, env, h, loc)  == [tag |-> "send", to |-> to, msg |-> msg,
                                    k |-> k, env |-> env, h |-> h, loc |-> loc]
OReply(from, val, k, env, h, loc) == [tag |-> "reply", from |-> from, val |-> val,
                                      k |-> k, env |-> env, h |-> h, loc |-> loc]
(* A nondeterministic choice among the elements of the list opts. *)
OChoose(opts, k, env, h, loc)   == [tag |-> "choose", opts |-> opts,
                                    k |-> k, env |-> env, h |-> h, loc |-> loc]
(* A call into the runtime: links, monitors, timers, references. *)
OSys(op, args, k, env, h, loc)  == [tag |-> "sys", op |-> op, args |-> args,
                                    k |-> k, env |-> env, h |-> h, loc |-> loc]
(* Wait in a receive; `after` is the timeout term (infinity for none). *)
ORecv(after, k, env, h, loc)    == [tag |-> "recv", after |-> after,
                                    k |-> k, env |-> env, h |-> h, loc |-> loc]
OUnsup(id, loc)               == [tag |-> "unsupported", id |-> id, loc |-> loc]
=============================================================================
