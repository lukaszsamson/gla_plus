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
\* A list whose last tail is not a list: [a, b | t]. s is not empty and t
\* is not a list (BifCons and Tl keep it so).
TImp(s, t) == [il |-> s, it |-> t]
TMap(f)    == [m |-> f]
TPid(p)    == [p |-> p]
TRef(p, n) == [r |-> <<p, n>>]
TBin(s)    == [b |-> s]
(* A closure: which fn it is, its arity, and the values it captured. *)
TFun(id, gla_arity, gla_caps) == [f |-> <<id, gla_arity, gla_caps>>]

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

\* How compiled code names the result of a call (see bind_result in the
\* compiler for why not LET and not a set).
GlaBind(gla_v, GlaF(_)) == GlaF(gla_v)
EmptyHeap == [next |-> 0, tabs |-> <<>>, pd |-> <<>>]

(* An error also has a class (error, exit, throw) and the heap as it was   *)
(* when it was raised. Operators of the library return Err(reason), which  *)
(* is an error of class error raised with the heap unchanged.              *)
ErrC(c, r, h)  == [ok |-> FALSE, v |-> r, c |-> c, h |-> h]
ErrClass(x)    == IF "c" \in DOMAIN x THEN x.c ELSE TAtom("error")
ErrHeap(x, h)  == IF "h" \in DOMAIN x THEN x.h ELSE h
RawReason(r) == IF "gla_frames" \in DOMAIN r THEN r.gla_reason ELSE r
ErrorTrace(r) == IF "gla_frames" \in DOMAIN r THEN r.gla_frames ELSE TList(<<>>)
WithTrace(r, t) == IF t = TList(<<>>) THEN r ELSE [gla_reason |-> r, gla_frames |-> t]
(* The exit reason of a process that does not catch it. *)
\* The exit reason of a process that an exception ends: {Reason,
\* Stacktrace} for an error, {{nocatch, Value}, Stacktrace} for a throw,
\* the reason itself for an exit. The stacktrace is the empty list.
\* (The model's own stops, an integer out of bounds and unsupported code,
\* are not Erlang errors and stay as they are.)
ExitReason(c, gla_err) ==
  LET r == RawReason(gla_err) IN
  IF r = TAtom("$gla_int_overflow")
     \/ (DOMAIN r = {"t"} /\ Len(r.t) = 2 /\ r.t[1] = TAtom("$gla_unsupported"))
  THEN r
  ELSE IF c = TAtom("throw") THEN TTup(<<TTup(<<TAtom("nocatch"), r>>), TList(<<>>)>>)
  ELSE IF c = TAtom("error") THEN TTup(<<r, TList(<<>>)>>)
  ELSE r
(* What a handler gets in place of the stack trace: enough to raise the    *)
(* same class again.                                                       *)
TraceToken(c, r) == TTup(<<TAtom("$gla_trace"), c, ErrorTrace(r)>>)
TraceFor(x) == TraceToken(ErrClass(x), x.v)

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
IsImp(x)    == DOMAIN x = {"il", "it"}
IsCons(x)   == (Is(x, "l") /\ Len(x.l) > 0) \/ IsImp(x)
IsMap(x)    == Is(x, "m")
IsPid(x)    == Is(x, "p")
IsRef(x)    == Is(x, "r")
IsFun(x)    == Is(x, "f")
IsBool(x)   == Is(x, "a") /\ x.a \in {"true", "false"}
Elem(x, n)  == x.t[n]
Hd(x)       == IF IsImp(x) THEN Head(x.il) ELSE Head(x.l)
Tl(x)       == IF IsImp(x) THEN (IF Len(x.il) = 1 THEN x.it ELSE TImp(Tail(x.il), x.it))
               ELSE TList(Tail(x.l))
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
(* {:via, Module, Name}: Module's own functions say who has the name. If   *)
(* they are code of the scenario they are called (GlaViaAsk, and the via_  *)
(* functions of GlaPlus.Prelude); what gets to the kernel stops the check. *)
(* (So does a name of Registry that is neither {registry, key} nor         *)
(* {registry, key, value}.) gla_f: the function asked, gla_use: for what.  *)
GlaViaOther(t) == Is(t, "t") /\ Len(t.t) = 3 /\ t.t[1] = TAtom("via")
                  /\ ~(t.t[2] = TAtom("Elixir.Registry") /\ Is(t.t[3], "t") /\ Len(t.t[3].t) \in {2, 3})
GlaViaAsk(t) == Is(t, "t") /\ Len(t.t) = 3 /\ t.t[1] = TAtom("via") /\ t.t[2] # TAtom("Elixir.Registry")
GlaViaText(t, gla_f, gla_use) ==
  IF t.t[2] = TAtom("Elixir.Registry")
  THEN "a {:via, Registry, _} name that is neither {registry, key} nor {registry, key, value} is not modelled"
  ELSE LET gla_m == IF Is(t.t[2], "a") THEN t.t[2].a ELSE "that is not an atom"
           gla_s == IF Len(gla_m) > 7 /\ SubSeq(gla_m, 1, 7) = "Elixir."
                    THEN SubSeq(gla_m, 8, Len(gla_m)) ELSE gla_m
       IN  "a :via name of the module " \o gla_s
           \o ": only Registry and modules of the scenario are modelled there, and the scenario has no "
           \o gla_s \o "." \o gla_f \o ", which " \o gla_use
           \o " calls (a name of :global can be written {:global, name})"
\* gla_have: the callbacks of the scenario's modules, <<module, function>>
GlaViaKnown(m, gla_f, gla_use, gla_have) ==
  IF <<m, gla_f>> \in gla_have THEN Ok(True)
  ELSE Err(TTup(<<TAtom("$gla_unsupported"), TAtom(GlaViaText(TTup(<<TAtom("via"), m, m>>), gla_f.a, gla_use.a))>>))
\* What GenServer.whereis/1 and the cast functions have a clause for: anything
\* else is a function_clause.
GlaServerRef(t) == \/ IsPid(t) \/ IsAtom(t)
                   \/ IsTup(t, 2) /\ IsAtom(t.t[1]) /\ (t.t[1] = TAtom("global") \/ IsAtom(t.t[2]))
                   \/ IsTup(t, 3) /\ t.t[1] = TAtom("via")
\* GenServer.whereis/1 inside code that is no step: gla_found is what has the
\* name GlaRefHere(x, h). {Name, Node} of another node is the answer itself.
GlaNamedAt(x) == IsTup(x, 2) /\ IsAtom(x.t[1]) /\ x.t[1] # TAtom("global") /\ IsAtom(x.t[2])
GlaRefHere(x, h) == IF GlaNamedAt(x) /\ x.t[2] = h.site THEN x.t[1] ELSE x
GlaWhereis(x, h, gla_found) ==
  IF ~GlaServerRef(x) THEN Err(TAtom("function_clause"))
  ELSE IF GlaNamedAt(x) /\ x.t[2] # h.site THEN Ok(x) ELSE gla_found
\* The name of a server that the start has looked up already: the new process
\* registers it with Module's function before init/1 (GlaNaming).
GlaViaName(t) == DOMAIN t = {"t", "gla_via"}
\* The first tuple of a list with the atom k in front, as lists:keyfind/3
\* finds it (whatever its size), or 0.
GlaFirstOpt(gla_opts, k) ==
  LET S == {i \in 1..Len(gla_opts) : IsTuple(gla_opts[i]) /\ Len(gla_opts[i].t) > 0 /\ gla_opts[i].t[1] = TAtom(k)}
  IN  IF S = {} THEN 0 ELSE CHOOSE i \in S : \A j \in S : i <= j
GlaViaOpt(gla_opts) ==
  /\ IsList(gla_opts)
  /\ LET i == GlaFirstOpt(gla_opts.l, "name")
     IN i # 0 /\ Len(gla_opts.l[i].t) = 2 /\ GlaViaAsk(gla_opts.l[i].t[2])
\* Only via_spawn, after a successful lookup, may mark the name. An
\* ordinary tuple supplied by the caller must never enter GlaNaming.
GlaViaStart(gla_args) ==
  LET gla_mark(x) == [t |-> x.t, gla_via |-> TRUE]
  IN  IF Len(gla_args) = 5 THEN [gla_args EXCEPT ![5] = gla_mark(@)]
      ELSE LET i == GlaFirstOpt(gla_args[3].l, "name")
           IN [gla_args EXCEPT ![3].l[i].t[2] = gla_mark(@)]
\* An option of spawn_opt: of a start: "" if the process starts and the
\* model has nothing to add, "badarg" if every release refuses it, else why
\* the check stops (docs/STEP41.md, step 210, has the table of the BEAM).
\* gla_linked: the start links anyway. gla_mail: a message can arrive after
\* a later one of another process (async_signals: :all).
GlaSpawnOpt(o, gla_linked, gla_mail) ==
  LET gla_key == IF IsTuple(o) /\ Len(o.t) > 0 /\ IsAtom(o.t[1]) THEN o.t[1].a ELSE ""
      v == o.t[2]
      gla_when(gla_ok) == IF gla_ok THEN "" ELSE "badarg"
      gla_size(x) == IsInt(x) /\ x.i >= 0
      gla_flag(k) == HasKey(v, TAtom(k)) => IsBool(MapGet(v, TAtom(k)))
  IN IF o = TAtom("link")
     THEN IF gla_linked THEN "" ELSE "spawn_opt: [:link] of a start without a link"
     ELSE IF o = TAtom("monitor") THEN "badarg"
     \* (proc_lib looks for the option monitor itself)
     ELSE IF gla_key = "monitor" THEN IF IsTup(o, 2) THEN "badarg" ELSE "spawn_opt: a monitor that is no pair"
     ELSE IF ~IsTup(o, 2) THEN "badarg"
     ELSE CASE gla_key = "priority" ->
                 gla_when(v \in {TAtom("low"), TAtom("normal"), TAtom("high"), TAtom("max")})
            [] gla_key \in {"fullsweep_after", "min_heap_size", "min_bin_vheap_size"} -> gla_when(gla_size(v))
            [] gla_key = "async_dist" -> gla_when(IsBool(v))
            [] gla_key = "message_queue_data" ->
                 IF v = TAtom("off_heap") /\ ~gla_mail
                 THEN "spawn_opt: [message_queue_data: :off_heap] (messages of different senders can overtake each other: async_signals: :all has that)"
                 ELSE gla_when(v \in {TAtom("on_heap"), TAtom("off_heap")})
            \* (0: no limit. With another one the BEAM can kill the process.)
            [] gla_key = "max_heap_size" ->
                 IF IsMap(v) /\ ~(/\ HasKey(v, TAtom("size")) /\ gla_size(MapGet(v, TAtom("size")))
                                  /\ gla_flag("kill") /\ gla_flag("error_logger") /\ gla_flag("include_shared_binaries"))
                 THEN "badarg"
                 ELSE IF ~IsMap(v) /\ ~gla_size(v) THEN "badarg"
                 ELSE IF (IF IsMap(v) THEN MapGet(v, TAtom("size")) ELSE v) = TInt(0) THEN ""
                 ELSE "spawn_opt: [max_heap_size: size] with a size other than 0"
            \* ({link, [priority]}, {link, []}: OTP 28)
            [] gla_key = "link" ->
                 IF IsList(v) /\ \A i \in 1..Len(v.l) : v.l[i] = TAtom("priority")
                 THEN "spawn_opt: [link: options]" ELSE "badarg"
            [] gla_key = "scheduler" -> "spawn_opt: [scheduler: id]"
            [] OTHER -> "badarg"
GlaSpawnOpts(gla_opts) ==
  LET i == GlaFirstOpt(gla_opts, "spawn_opt") IN IF i = 0 THEN TList(<<>>) ELSE gla_opts[i].t[2]
\* spawn_opt: with something that erlang:spawn_opt/4 or proc_lib refuses
GlaSpawnBad(gla_opts, gla_linked, gla_mail) ==
  LET gla_so == GlaSpawnOpts(gla_opts)
  IN  ~IsList(gla_so) \/ \E i \in 1..Len(gla_so.l) : GlaSpawnOpt(gla_so.l[i], gla_linked, gla_mail) = "badarg"
\* The options of a start: "" if the model has them (or OTP passes over
\* them), else why the check stops. Of several timeouts and spawn_opts the
\* first counts; GenServer (gla_elixir) takes every name out, which raises
\* if there is something that is no pair.
GlaStartOpts(gla_opts, gla_elixir, gla_linked, gla_mail) ==
  LET n == Len(gla_opts)
      gla_at(k) == GlaFirstOpt(gla_opts, k)
      gla_odd(k) == gla_at(k) # 0 /\ ~IsTup(gla_opts[gla_at(k)], 2)
      gla_no(gla_x) == "GenServer.start with the option " \o gla_x \o " is not modelled (name, timeout, a spawn_opt that changes nothing the model has, and options that OTP ignores are)"
      gla_names == {i \in 1..n : IsTuple(gla_opts[i]) /\ Len(gla_opts[i].t) > 0 /\ gla_opts[i].t[1] = TAtom("name")}
      gla_so == GlaSpawnOpts(gla_opts)
      gla_stops == IF ~IsList(gla_so) THEN {}
                   ELSE {i \in 1..Len(gla_so.l) : GlaSpawnOpt(gla_so.l[i], gla_linked, gla_mail) \notin {"", "badarg"}}
  IN IF gla_elixir /\ \E i \in gla_names : ~IsTup(gla_opts[i], 2) THEN gla_no("name that is no pair")
     ELSE IF gla_elixir /\ gla_names # {} /\ \E i \in 1..n : ~IsTup(gla_opts[i], 2)
     THEN gla_no("name beside one that is no pair")
     ELSE IF gla_at("debug") # 0 THEN gla_no("debug")
     ELSE IF gla_at("hibernate_after") # 0 THEN gla_no("hibernate_after")
     ELSE IF gla_odd("timeout") THEN gla_no("timeout that is no pair")
     ELSE IF gla_odd("spawn_opt") THEN gla_no("spawn_opt that is no pair")
     ELSE IF gla_stops # {}
     THEN gla_no(GlaSpawnOpt(gla_so.l[CHOOSE i \in gla_stops : \A j \in gla_stops : i <= j], gla_linked, gla_mail))
     ELSE ""
GlaNoNames(gla_opts) ==
  IF IsList(gla_opts) THEN TList(SelectSeq(gla_opts.l, LAMBDA o : ~(IsTuple(o) /\ Len(o.t) > 0 /\ o.t[1] = TAtom("name")))) ELSE gla_opts
TraceClass(t)  == IF Is(t, "t") /\ Len(t.t) = 3 /\ t.t[1] = TAtom("$gla_trace")
                  THEN t.t[2] ELSE TAtom("error")
(* The model's own stops are not Erlang errors: no try catches them. *)
Uncatchable(r) == RawReason(r) = IntOverflow \/ IsUnsupported(RawReason(r))
(* The exception/1 that `defexception` writes: `dflt` is the struct with   *)
(* its default fields. A binary is the message (if the struct has one), a  *)
(* list of {field, value} is put into the struct, a field the struct does  *)
(* not have is a KeyError (what __struct__/1 raises).                      *)
RECURSIVE ExcFields(_, _)
ExcFields(m, gla_kv) ==
  IF gla_kv = <<>> THEN Ok(TMap(m))
  ELSE IF ~(Is(Head(gla_kv), "t") /\ Len(Head(gla_kv).t) = 2) THEN Err(TAtom("function_clause"))
  ELSE IF Head(gla_kv).t[1] \notin DOMAIN m
  THEN Err(TMap([k \in {TAtom("__struct__"), TAtom("__exception__"), TAtom("key"),
                        TAtom("term"), TAtom("message")} |->
                  IF k = TAtom("__struct__") THEN TAtom("Elixir.KeyError")
                  ELSE IF k = TAtom("__exception__") THEN True
                  ELSE IF k = TAtom("key") THEN Head(gla_kv).t[1]
                  ELSE TAtom("nil")]))
  ELSE ExcFields([m EXCEPT ![Head(gla_kv).t[1]] = Head(gla_kv).t[2]], Tail(gla_kv))
ExceptionOf(gla_dflt, gla_hasmsg, arg) ==
  IF Is(arg, "b")
  THEN (IF gla_hasmsg THEN Ok(TMap([gla_dflt.m EXCEPT ![TAtom("message")] = arg]))
        ELSE Err(TAtom("function_clause")))
  ELSE IF Is(arg, "l") THEN ExcFields(gla_dflt.m, arg.l)
  ELSE Err(TAtom("function_clause"))
Exc(gla_moduleName, msg) == TMap([k \in {TAtom("__struct__"), TAtom("__exception__"), TAtom("message")} |->
                        IF k = TAtom("__struct__") THEN TAtom(gla_moduleName)
                        ELSE IF k = TAtom("__exception__") THEN True ELSE TBin(msg)])
(* Exception.normalize/3: the struct that `rescue` sees for an error that   *)
(* is not an exception yet (ErlangError.normalize/2 of Elixir). Fields     *)
(* that the BEAM fills from the stack trace are nil (the module, function  *)
(* and arity of a FunctionClauseError), unless the failure has a frame:    *)
(* failed map BIFs and calls of a function that is not exported have one.  *)
ExcS(gla_moduleName, names, gla_vals) ==
  TMap([k \in {TAtom("__struct__"), TAtom("__exception__")} \cup {TAtom(names[i]) : i \in 1..Len(names)} |->
          IF k = TAtom("__struct__") THEN TAtom(gla_moduleName)
          ELSE IF k = TAtom("__exception__") THEN True
          ELSE gla_vals[CHOOSE i \in 1..Len(names) : TAtom(names[i]) = k]])
ExcTagged(x, tag, n) == Is(x, "t") /\ Len(x.t) = n /\ x.t[1] = TAtom(tag)
KeyErrorTerm(t) ==
  IF ~IsList(t) \/ t.l = <<>> THEN TAtom("nil")
  ELSE LET f == Head(t.l) IN
       IF ~IsTup(f, 4) \/ ~IsList(f.t[3]) THEN TAtom("nil")
       ELSE LET args == f.t[3].l
                gla_mfa == <<f.t[1], f.t[2], Len(args)>>
            IN CASE gla_mfa \in {<<TAtom("erlang"), TAtom("map_get"), 2>>, <<TAtom("maps"), TAtom("get"), 2>>} -> args[2]
                 [] gla_mfa = <<TAtom("maps"), TAtom("update"), 3>> -> args[3]
                 [] gla_mfa \in {<<TAtom("Elixir.Map"), TAtom("update!"), 3>>, <<TAtom("Elixir.Map"), TAtom("get_and_update!"), 3>>} -> args[1]
                 [] OTHER -> TAtom("nil")
\* module, function and arity of the call that found no function: the first
\* frame, where the call has written one (nil otherwise)
UndefFields(t) ==
  IF IsList(t) /\ t.l # <<>> /\ IsTup(t.l[1], 4) /\ IsList(t.l[1].t[3])
  THEN <<t.l[1].t[1], t.l[1].t[2], TInt(Len(t.l[1].t[3].l))>>
  ELSE <<TAtom("nil"), TAtom("nil"), TAtom("nil")>>
ExcNormalize(kind, x, t) ==
  IF kind # TAtom("error") THEN Ok(x)
  ELSE IF Is(x, "m") /\ TAtom("__exception__") \in DOMAIN x.m /\ x.m[TAtom("__exception__")] = True
          /\ TAtom("__struct__") \in DOMAIN x.m /\ IsAtom(x.m[TAtom("__struct__")]) THEN Ok(x)
  \* ({:badarg, term}, and {:badkey, key, term} with a term that is no map:
  \* the message is made with inspect)
  ELSE IF ExcTagged(x, "badarg", 2) \/ (ExcTagged(x, "badkey", 3) /\ ~Is(x.t[3], "m"))
  THEN Err(Unsupported(-12))
  ELSE IF x = TAtom("badarg")
  THEN Ok(Exc("Elixir.ArgumentError", <<97, 114, 103, 117, 109, 101, 110, 116, 32, 101, 114, 114, 111, 114>>))   \* "argument error"
  ELSE IF x = TAtom("badarith")
  THEN Ok(Exc("Elixir.ArithmeticError",   \* "bad argument in arithmetic expression"
              <<98, 97, 100, 32, 97, 114, 103, 117, 109, 101, 110, 116, 32, 105, 110, 32, 97, 114, 105, 116, 104, 109, 101, 116, 105, 99, 32, 101, 120, 112, 114, 101, 115, 115, 105, 111, 110>>))
  ELSE IF x = TAtom("system_limit")
  THEN Ok(Exc("Elixir.SystemLimitError", <<97, 32, 115, 121, 115, 116, 101, 109, 32, 108, 105, 109, 105, 116, 32, 104, 97, 115, 32, 98, 101, 101, 110, 32, 114, 101, 97, 99, 104, 101, 100>>))
  ELSE IF x = TAtom("cond_clause")
  THEN Ok(ExcS("Elixir.CondClauseError", <<>>, <<>>))
  ELSE IF x = TAtom("function_clause")
  THEN Ok(ExcS("Elixir.FunctionClauseError",
               <<"module", "function", "arity", "kind", "args", "clauses">>,
               <<TAtom("nil"), TAtom("nil"), TAtom("nil"), TAtom("nil"), TAtom("nil"), TAtom("nil")>>))
  ELSE IF x = TAtom("undef")
  THEN Ok(ExcS("Elixir.UndefinedFunctionError",
               <<"module", "function", "arity", "reason", "message">>,
               UndefFields(t) \o <<TAtom("nil"), TAtom("nil")>>))
  ELSE IF ExcTagged(x, "badmatch", 2) THEN Ok(ExcS("Elixir.MatchError", <<"term">>, <<x.t[2]>>))
  ELSE IF ExcTagged(x, "case_clause", 2) THEN Ok(ExcS("Elixir.CaseClauseError", <<"term">>, <<x.t[2]>>))
  ELSE IF ExcTagged(x, "else_clause", 2) THEN Ok(ExcS("Elixir.WithClauseError", <<"term">>, <<x.t[2]>>))
  ELSE IF ExcTagged(x, "try_clause", 2) THEN Ok(ExcS("Elixir.TryClauseError", <<"term">>, <<x.t[2]>>))
  ELSE IF ExcTagged(x, "badmap", 2) THEN Ok(ExcS("Elixir.BadMapError", <<"term">>, <<x.t[2]>>))
  ELSE IF ExcTagged(x, "badfun", 2) THEN Ok(ExcS("Elixir.BadFunctionError", <<"term">>, <<x.t[2]>>))
  ELSE IF ExcTagged(x, "badkey", 2)
  THEN Ok(ExcS("Elixir.KeyError", <<"key", "term", "message">>, <<x.t[2], KeyErrorTerm(t), TAtom("nil")>>))
  ELSE IF ExcTagged(x, "badkey", 3)
  THEN Ok(ExcS("Elixir.KeyError", <<"key", "term", "message">>, <<x.t[2], x.t[3], TAtom("nil")>>))
  ELSE IF ExcTagged(x, "badbool", 3)
  THEN Ok(ExcS("Elixir.BadBooleanError", <<"operator", "term">>, <<x.t[2], x.t[3]>>))
  ELSE IF ExcTagged(x, "badarity", 2) /\ Is(x.t[2], "t") /\ Len(x.t[2].t) = 2
  THEN Ok(ExcS("Elixir.BadArityError", <<"function", "args">>, <<x.t[2].t[1], x.t[2].t[2]>>))
  ELSE Ok(ExcS("Elixir.ErlangError", <<"original", "reason">>, <<x, TAtom("nil")>>))
(* Binaries: sequences of bytes. *)
RECURSIVE CatSeq(_)
CatSeq(s) == IF s = <<>> THEN <<>> ELSE Head(s).b \o CatSeq(Tail(s))
BinCat(gla_parts) == IF \A i \in 1..Len(gla_parts) : Is(gla_parts[i], "b") THEN Ok(TBin(CatSeq(gla_parts)))
                 ELSE Err(TAtom("badarg"))
\* iolist_to_binary: bytes, binaries, and lists of those, nested as deep
\* as they like
RECURSIVE IoText(_), IoDeepOk(_)
IsByte(x) == Is(x, "i") /\ x.i >= 0 /\ x.i <= 255
\* (an improper list too, when what it ends with is a binary: [A | <<"b">>])
IoDeepOk(x) == \/ Is(x, "b")
               \/ IsList(x) /\ \A i \in 1..Len(x.l) : IsByte(x.l[i]) \/ IoDeepOk(x.l[i])
               \/ "il" \in DOMAIN x /\ Is(x.it, "b")
                  /\ \A i \in 1..Len(x.il) : IsByte(x.il[i]) \/ IoDeepOk(x.il[i])
IoText(x) == IF Is(x, "b") THEN x.b
             ELSE IF Is(x, "i") THEN <<x.i>>
             ELSE IF "il" \in DOMAIN x THEN IoText(TList(x.il)) \o x.it.b
             ELSE IF x.l = <<>> THEN <<>>
             ELSE IoText(x.l[1]) \o IoText(TList(Tail(x.l)))
IoToBin(x) == IF IoDeepOk(x) THEN Ok(TBin(IoText(x))) ELSE Err(TAtom("badarg"))
\* list_to_binary/1 takes a list only (iolist_to_binary/1 a binary too)
ListToBin(x) == IF Is(x, "l") \/ IsImp(x) THEN IoToBin(x) ELSE Err(TAtom("badarg"))
\* Bytes of a binary, for patterns: `off` bytes have been taken already.
IsBin(x) == Is(x, "b")
RECURSIVE Pow2(_)
Pow2(n) == IF n = 0 THEN 1 ELSE 2 * Pow2(n - 1)
RECURSIVE BytesAcc(_, _)
BytesAcc(bs, v) ==
  IF bs = <<>> THEN v
  ELSE IF v < -8388608 \/ v > 8388607 THEN Assert(FALSE, "GLA_OVERFLOW binary integer exceeds TLC's range")
  ELSE BytesAcc(Tail(bs), v * 256 + Head(bs))
BytesInt(s) == BytesAcc(s, 0)
BinHas(x, gla_off, n) == n >= 0 /\ gla_off + n <= Len(x.b)
BinInt(x, gla_off, n) == TInt(BytesInt(SubSeq(x.b, gla_off + 1, gla_off + n)))
\* an integer of n bytes that is little-endian (the first byte the lowest)
\* and / or signed (two's complement)
RevSeq(s) == [i \in 1..Len(s) |-> s[Len(s) + 1 - i]]
BinIntX(x, gla_off, n, gla_little, gla_signed) ==
  LET gla_field == SubSeq(x.b, gla_off + 1, gla_off + n)
      bs == IF gla_little THEN RevSeq(gla_field) ELSE gla_field
  IN IF gla_signed /\ n > 0 /\ Head(bs) >= 128 THEN TInt(BytesAcc(Tail(bs), Head(bs) - 256))
     ELSE TInt(BytesInt(bs))
\* a field of `bits` bits inside the n bytes at off, `shift` bits from their end
BinBits(x, gla_off, n, gla_shift, gla_bits) ==
  TInt((BytesInt(SubSeq(x.b, gla_off + 1, gla_off + n)) \div Pow2(gla_shift)) % Pow2(gla_bits))
BinSub(x, gla_off, n) == TBin(SubSeq(x.b, gla_off + 1, gla_off + n))
BinRest(x, gla_off)   == TBin(SubSeq(x.b, gla_off + 1, Len(x.b)))
BinIs(x, gla_off, bs) == gla_off + Len(bs) <= Len(x.b) /\ SubSeq(x.b, gla_off + 1, gla_off + Len(bs)) = bs
\* one UTF-8 code point
Utf8Len(x, gla_off) == LET c == x.b[gla_off + 1]
                   IN  IF c < 128 THEN 1 ELSE IF c < 224 THEN 2 ELSE IF c < 240 THEN 3 ELSE 4
\* where the code point at off ends (compiled patterns name off once)
GlaUtf8End(x, gla_off) == gla_off + Utf8Len(x, gla_off)
Utf8Ok(x, gla_off) ==
  /\ gla_off < Len(x.b)
  /\ LET c == x.b[gla_off + 1]
         n == Utf8Len(x, gla_off)
     IN  /\ c < 128 \/ (c >= 194 /\ c <= 244)
         /\ gla_off + n <= Len(x.b)
         /\ \A i \in 2..n : x.b[gla_off + i] >= 128 /\ x.b[gla_off + i] <= 191
         \* not a longer form of a smaller code point, not a surrogate,
         \* not beyond U+10FFFF
         /\ c = 224 => x.b[gla_off + 2] >= 160
         /\ c = 237 => x.b[gla_off + 2] <= 159
         /\ c = 240 => x.b[gla_off + 2] >= 144
         /\ c = 244 => x.b[gla_off + 2] <= 143
Utf8Val(x, gla_off) ==
  LET c == x.b[gla_off + 1]
      n == Utf8Len(x, gla_off)
      t(i) == x.b[gla_off + i] - 128
  IN  TInt(IF n = 1 THEN c
           ELSE IF n = 2 THEN (c - 192) * 64 + t(2)
           ELSE IF n = 3 THEN (c - 224) * 4096 + t(2) * 64 + t(3)
           ELSE (c - 240) * 262144 + t(2) * 4096 + t(3) * 64 + t(4))
\* Building: an integer as n bytes (what does not fit is cut off), a code
\* point as UTF-8, the first n bytes of a binary.
RECURSIVE IntBytesN(_, _)
IntBytesN(v, n) == IF n = 0 THEN <<>> ELSE IntBytesN(v \div 256, n - 1) \o <<(v % 256)>>
BinOfInt(x, n) == IF Is(x, "i") /\ Is(n, "i") /\ n.i >= 0 /\ x.i >= 0
                  THEN Ok(TBin(IntBytesN(x.i, n.i)))
                  ELSE IF Is(x, "i") /\ Is(n, "i") /\ n.i >= 0 THEN Err(Unsupported(-5))
                  ELSE Err(TAtom("badarg"))
\* <<V:N/little>>, <<V:N/signed>>: the value modulo 2^(8n), as on the BEAM
BinOfIntX(x, n, gla_little) ==
  IF ~Is(x, "i") THEN Err(TAtom("badarg"))
  ELSE LET bs == IntBytesN(x.i, n)
       IN  Ok(TBin(IF gla_little THEN RevSeq(bs) ELSE bs))
\* fields of sizes[i] bits, one after the other, that fill whole bytes
RECURSIVE BitsSum(_, _)
BitsSum(gla_vs, gla_sizes) ==
  IF gla_vs = <<>> THEN 0
  ELSE (Head(gla_vs).i % Pow2(Head(gla_sizes))) + Pow2(Head(gla_sizes)) * BitsSum(Tail(gla_vs), Tail(gla_sizes))
RECURSIVE SeqSum(_)
SeqSum(s) == IF s = <<>> THEN 0 ELSE Head(s) + SeqSum(Tail(s))
BinOfBits(gla_vs, gla_sizes) ==
  IF \E i \in 1..Len(gla_vs) : ~Is(gla_vs[i], "i") THEN Err(TAtom("badarg"))
  ELSE Ok(TBin(IntBytesN(BitsSum(RevSeq(gla_vs), RevSeq(gla_sizes)), SeqSum(gla_sizes) \div 8)))
BinOfUtf8(x) ==
  IF ~Is(x, "i") \/ x.i < 0 \/ x.i > 1114111 \/ (x.i >= 55296 /\ x.i <= 57343)
  THEN Err(TAtom("badarg"))
  ELSE LET c == x.i
       IN  Ok(TBin(IF c < 128 THEN <<c>>
                   ELSE IF c < 2048 THEN <<192 + (c \div 64), 128 + (c % 64)>>
                   ELSE IF c < 65536
                   THEN <<224 + (c \div 4096), 128 + ((c \div 64) % 64), 128 + (c % 64)>>
                   ELSE <<240 + (c \div 262144), 128 + ((c \div 4096) % 64),
                          128 + ((c \div 64) % 64), 128 + (c % 64)>>))
BinTake(x, n) == IF Is(x, "b") /\ Is(n, "i") /\ n.i >= 0 /\ n.i <= Len(x.b)
                 THEN Ok(TBin(SubSeq(x.b, 1, n.i))) ELSE Err(TAtom("badarg"))
\* BIFs on binaries
BifByteSize(x) == IF Is(x, "b") THEN Ok(TInt(Len(x.b))) ELSE Err(TAtom("badarg"))
BifBitSize(x)  == IF Is(x, "b") THEN Ok(TInt(8 * Len(x.b))) ELSE Err(TAtom("badarg"))
\* (a negative length takes the bytes before the position)
BifBinaryPart(x, pos, gla_len) ==
  IF ~(Is(x, "b") /\ Is(pos, "i") /\ Is(gla_len, "i")) THEN Err(TAtom("badarg"))
  ELSE LET from == IF gla_len.i >= 0 THEN pos.i ELSE pos.i + gla_len.i
           to   == IF gla_len.i >= 0 THEN pos.i + gla_len.i ELSE pos.i
       IN  IF from >= 0 /\ to <= Len(x.b) /\ pos.i >= 0 /\ pos.i <= Len(x.b)
           THEN Ok(TBin(SubSeq(x.b, from + 1, to))) ELSE Err(TAtom("badarg"))
BifSplitBinary(x, pos) ==
  IF Is(x, "b") /\ Is(pos, "i") /\ pos.i >= 0 /\ pos.i <= Len(x.b)
  THEN Ok(TTup(<<TBin(SubSeq(x.b, 1, pos.i)), TBin(SubSeq(x.b, pos.i + 1, Len(x.b)))>>))
  ELSE Err(TAtom("badarg"))
BifBinaryToList(x) == IF Is(x, "b") THEN Ok(TList([i \in 1..Len(x.b) |-> TInt(x.b[i])]))
                      ELSE Err(TAtom("badarg"))
IoSize(x) == IF IoDeepOk(x) THEN Ok(TInt(Len(IoText(x)))) ELSE Err(TAtom("badarg"))
BinIdentity(x) == IF Is(x, "b") THEN Ok(x) ELSE Err(TAtom("badarg"))
\* digits to an integer, with an optional sign
IsDigits(s) == s # <<>> /\ \A i \in 1..Len(s) : s[i] >= 48 /\ s[i] <= 57
RECURSIVE DigitsInt(_)
DigitsInt(s) == IF s = <<>> THEN 0 ELSE DigitsInt(SubSeq(s, 1, Len(s) - 1)) * 10 + (s[Len(s)] - 48)
BifBinaryToInteger(x) ==
  IF ~Is(x, "b") \/ x.b = <<>> THEN Err(TAtom("badarg"))
  ELSE LET gla_neg  == x.b[1] = 45
           gla_clauseBody == IF x.b[1] = 45 \/ x.b[1] = 43 THEN Tail(x.b) ELSE x.b
       IN  IF IsDigits(gla_clauseBody) THEN InRange(IF gla_neg THEN 0 - DigitsInt(gla_clauseBody) ELSE DigitsInt(gla_clauseBody))
           ELSE Err(TAtom("badarg"))

\* String functions, on the bytes. Case mapping is for ASCII; patterns are
\* binaries (or, where Elixir takes them, lists of binaries).
StrUnsup == Err(Unsupported(-6))
FindSub(s, p) ==        \* where p first occurs in s, or 0
  LET S == {i \in 1..(Len(s) - Len(p) + 1) : SubSeq(s, i, i + Len(p) - 1) = p}
  IN  IF S = {} THEN 0 ELSE CHOOSE i \in S : \A j \in S : i <= j
RECURSIVE SplitAll(_, _), ReplaceAll(_, _, _), TrimL(_), TrimR(_), StripL(_, _), StripR(_, _)
SplitAll(s, p) == LET i == FindSub(s, p)
                  IN  IF i = 0 THEN <<s>>
                      ELSE <<SubSeq(s, 1, i - 1)>> \o SplitAll(SubSeq(s, i + Len(p), Len(s)), p)
ReplaceAll(s, p, r) == LET i == FindSub(s, p)
                       IN  IF i = 0 THEN s
                           ELSE SubSeq(s, 1, i - 1) \o r
                                \o ReplaceAll(SubSeq(s, i + Len(p), Len(s)), p, r)
IsWs(c) == c \in {32, 9, 10, 11, 12, 13}
TrimL(s) == IF s # <<>> /\ IsWs(Head(s)) THEN TrimL(Tail(s)) ELSE s
TrimR(s) == IF s # <<>> /\ IsWs(s[Len(s)]) THEN TrimR(SubSeq(s, 1, Len(s) - 1)) ELSE s
IsPrefix(p, s) == Len(p) <= Len(s) /\ SubSeq(s, 1, Len(p)) = p
IsSuffix(p, s) == Len(p) <= Len(s) /\ SubSeq(s, Len(s) - Len(p) + 1, Len(s)) = p
StripL(s, p) == IF IsPrefix(p, s) THEN StripL(SubSeq(s, Len(p) + 1, Len(s)), p) ELSE s
StripR(s, p) == IF IsSuffix(p, s) THEN StripR(SubSeq(s, 1, Len(s) - Len(p)), p) ELSE s
BinList(gla_seqs) == TList([i \in 1..Len(gla_seqs) |-> TBin(gla_seqs[i])])
Pat(p) == Is(p, "b") /\ p.b # <<>>
\* a pattern or a list of patterns, as a set of byte sequences
PatsOk(p) == Is(p, "b") \/ (IsList(p) /\ \A i \in 1..Len(p.l) : Is(p.l[i], "b"))
Pats(p) == IF Is(p, "b") THEN {p.b} ELSE {p.l[i].b : i \in 1..Len(p.l)}
Ascii(s) == \A i \in 1..Len(s) : s[i] < 128
\* String.length counts graphemes. For ASCII that is the bytes, with a
\* carriage return and line feed together as one; other text would need
\* the Unicode tables.
StrLength(x) == IF ~Is(x, "b") THEN Err(TAtom("function_clause"))
                ELSE IF ~Ascii(x.b) THEN StrUnsup
                ELSE Ok(TInt(Len(x.b) - Cardinality({i \in 1..(Len(x.b) - 1) :
                                                       x.b[i] = 13 /\ x.b[i + 1] = 10})))
StrDowncase(x) == IF ~Is(x, "b") THEN Err(TAtom("function_clause"))
                  ELSE IF ~Ascii(x.b) THEN StrUnsup
                  ELSE Ok(TBin([i \in 1..Len(x.b) |->
                                 IF x.b[i] >= 65 /\ x.b[i] <= 90 THEN x.b[i] + 32 ELSE x.b[i]]))
StrUpcase(x) == IF ~Is(x, "b") THEN Err(TAtom("function_clause"))
                ELSE IF ~Ascii(x.b) THEN StrUnsup
                ELSE Ok(TBin([i \in 1..Len(x.b) |->
                               IF x.b[i] >= 97 /\ x.b[i] <= 122 THEN x.b[i] - 32 ELSE x.b[i]]))
\* downcase/2, upcase/2: the modes that are the same for ASCII
StrDowncase2(x, mode) == IF mode \in {TAtom("default"), TAtom("ascii")} THEN StrDowncase(x) ELSE StrUnsup
StrUpcase2(x, mode)   == IF mode \in {TAtom("default"), TAtom("ascii")} THEN StrUpcase(x) ELSE StrUnsup
\* String.split/1: the words between white space (ASCII text)
RECURSIVE WordsOf(_, _)
WordsOf(s, gla_cur) ==
  IF s = <<>> THEN (IF gla_cur = <<>> THEN <<>> ELSE <<gla_cur>>)
  ELSE IF IsWs(Head(s)) THEN (IF gla_cur = <<>> THEN <<>> ELSE <<gla_cur>>) \o WordsOf(Tail(s), <<>>)
  ELSE WordsOf(Tail(s), Append(gla_cur, Head(s)))
StrSplit1(x) == IF ~Is(x, "b") THEN Err(TAtom("function_clause"))
                ELSE IF ~Ascii(x.b) THEN StrUnsup
                ELSE Ok(BinList(WordsOf(x.b, <<>>)))
StrSplit(x, p) == IF Is(x, "b") /\ Pat(p) THEN Ok(BinList(SplitAll(x.b, p.b))) ELSE StrUnsup
\* String.split/3: trim: and parts: (one of them, or none)
RECURSIVE SplitN(_, _, _)
SplitN(s, p, n) == IF n <= 1 THEN <<s>>
                   ELSE LET i == FindSub(s, p)
                        IN  IF i = 0 THEN <<s>>
                            ELSE <<SubSeq(s, 1, i - 1)>> \o SplitN(SubSeq(s, i + Len(p), Len(s)), p, n - 1)
StrSplit3(x, p, opts) ==
  IF ~(Is(x, "b") /\ Pat(p)) THEN StrUnsup
  ELSE IF opts = Nil \/ opts = TList(<<TTup(<<TAtom("trim"), False>>)>>)
          \/ opts = TList(<<TTup(<<TAtom("parts"), TAtom("infinity")>>)>>)
  THEN StrSplit(x, p)
  ELSE IF opts = TList(<<TTup(<<TAtom("trim"), True>>)>>)
  THEN Ok(BinList(SelectSeq(SplitAll(x.b, p.b), LAMBDA q : q # <<>>)))
  ELSE IF Is(opts, "l") /\ Len(opts.l) = 1 /\ Is(opts.l[1], "t") /\ Len(opts.l[1].t) = 2
          /\ opts.l[1].t[1] = TAtom("parts") /\ Is(opts.l[1].t[2], "i") /\ opts.l[1].t[2].i >= 1
  THEN Ok(BinList(SplitN(x.b, p.b, opts.l[1].t[2].i)))
  ELSE StrUnsup
\* Functions that count graphemes, for text in which a grapheme is a byte:
\* ASCII without a carriage return (which makes one grapheme with a line
\* feed). Other text would need the Unicode tables.
Plain(s) == \A i \in 1..Len(s) : s[i] < 128 /\ s[i] # 13
StrIdx(n, i) == IF i >= 0 THEN i ELSE n + i     \* a position from the end
StrAt(x, i) == IF ~Is(x, "b") \/ ~Is(i, "i") THEN Err(TAtom("function_clause"))
               ELSE IF ~Plain(x.b) THEN StrUnsup
               ELSE LET j == StrIdx(Len(x.b), i.i)
                    IN  Ok(IF j >= 0 /\ j < Len(x.b) THEN TBin(<<x.b[j + 1]>>) ELSE TAtom("nil"))
StrFirst(x) == IF ~Is(x, "b") THEN Err(TAtom("function_clause"))
               ELSE IF ~Plain(x.b) THEN StrUnsup
               ELSE Ok(IF x.b = <<>> THEN TAtom("nil") ELSE TBin(<<x.b[1]>>))
StrLast(x) == IF ~Is(x, "b") THEN Err(TAtom("function_clause"))
              ELSE IF ~Plain(x.b) THEN StrUnsup
              ELSE Ok(IF x.b = <<>> THEN TAtom("nil") ELSE TBin(<<x.b[Len(x.b)]>>))
StrSlice3(x, st, gla_ln) ==
  IF ~Is(x, "b") \/ ~Is(st, "i") \/ ~Is(gla_ln, "i") \/ gla_ln.i < 0 THEN Err(TAtom("function_clause"))
  ELSE IF ~Plain(x.b) THEN StrUnsup
  ELSE LET n == Len(x.b)
           a == IF st.i >= 0 THEN st.i ELSE (IF n + st.i < 0 THEN 0 ELSE n + st.i)
           e == IF a + gla_ln.i > n THEN n ELSE a + gla_ln.i
       IN  Ok(TBin(IF a >= n THEN <<>> ELSE SubSeq(x.b, a + 1, e)))
StrReverse(x) == IF ~Is(x, "b") THEN Err(TAtom("function_clause"))
                 ELSE IF ~Plain(x.b) THEN StrUnsup
                 ELSE Ok(TBin([i \in 1..Len(x.b) |-> x.b[Len(x.b) + 1 - i]]))
StrSplitAt(x, i) ==
  IF ~Is(x, "b") \/ ~Is(i, "i") THEN Err(TAtom("function_clause"))
  ELSE IF ~Plain(x.b) THEN StrUnsup
  ELSE LET n == Len(x.b)
           j == IF i.i >= 0 THEN (IF i.i > n THEN n ELSE i.i) ELSE (IF n + i.i < 0 THEN 0 ELSE n + i.i)
       IN  Ok(TTup(<<TBin(SubSeq(x.b, 1, j)), TBin(SubSeq(x.b, j + 1, n))>>))
StrCapitalize(x) ==
  IF ~Is(x, "b") THEN Err(TAtom("function_clause"))
  ELSE IF ~Plain(x.b) THEN StrUnsup
  ELSE Ok(TBin([i \in 1..Len(x.b) |->
                 IF i = 1 /\ x.b[i] >= 97 /\ x.b[i] <= 122 THEN x.b[i] - 32
                 ELSE IF i > 1 /\ x.b[i] >= 65 /\ x.b[i] <= 90 THEN x.b[i] + 32 ELSE x.b[i]]))
\* padding: the graphemes of the padding, one after the other, as often as needed
StrPadding(gla_pad, k) == [i \in 1..k |-> gla_pad[((i - 1) % Len(gla_pad)) + 1]]
StrPad(x, n, gla_pad, gla_leading) ==
  IF IsList(gla_pad) /\ gla_pad.l # <<>> /\ IsBin(x) /\ IsInt(n) /\ n.i >= 0
  THEN IF ~Plain(x.b) THEN StrUnsup
       ELSE IF n.i <= Len(x.b) THEN Ok(x)
       ELSE LET gla_fill == IoToBin(TList(StrPadding(gla_pad.l, n.i - Len(x.b))))
            IN IF ~gla_fill.ok THEN gla_fill ELSE Ok(TBin(IF gla_leading THEN gla_fill.v.b \o x.b ELSE x.b \o gla_fill.v.b))
  ELSE IF ~Is(x, "b") \/ ~Is(n, "i") \/ n.i < 0 \/ ~Is(gla_pad, "b") \/ gla_pad.b = <<>> THEN Err(TAtom("function_clause"))
  ELSE IF ~Plain(x.b) \/ ~Plain(gla_pad.b) THEN StrUnsup
  ELSE IF n.i <= Len(x.b) THEN Ok(x)
  ELSE LET gla_fill == StrPadding(gla_pad.b, n.i - Len(x.b))
       IN  Ok(TBin(IF gla_leading THEN gla_fill \o x.b ELSE x.b \o gla_fill))
StrPadLeading(x, n, gla_pad)  == StrPad(x, n, gla_pad, TRUE)
StrPadTrailing(x, n, gla_pad) == StrPad(x, n, gla_pad, FALSE)
StrPadLeading2(x, n)  == StrPad(x, n, TBin(<<32>>), TRUE)
StrPadTrailing2(x, n) == StrPad(x, n, TBin(<<32>>), FALSE)
StrReplacePrefix(x, p, r) ==
  IF ~Is(x, "b") \/ ~Is(p, "b") \/ ~Is(r, "b") THEN Err(TAtom("function_clause"))
  ELSE Ok(IF IsPrefix(p.b, x.b) THEN TBin(r.b \o SubSeq(x.b, Len(p.b) + 1, Len(x.b))) ELSE x)
\* String.replace_leading/3, replace_trailing/3: every repetition at that end
RECURSIVE CountL(_, _), CountR(_, _), Times(_, _)
CountL(s, p) == IF IsPrefix(p, s) THEN 1 + CountL(SubSeq(s, Len(p) + 1, Len(s)), p) ELSE 0
CountR(s, p) == IF IsSuffix(p, s) THEN 1 + CountR(SubSeq(s, 1, Len(s) - Len(p)), p) ELSE 0
Times(r, n)  == IF n = 0 THEN <<>> ELSE r \o Times(r, n - 1)
StrReplaceLeading(x, p, r) ==
  IF ~Is(x, "b") \/ ~Is(p, "b") \/ ~Is(r, "b") THEN Err(TAtom("function_clause"))
  ELSE IF p.b = <<>> THEN StrUnsup
  ELSE Ok(TBin(Times(r.b, CountL(x.b, p.b)) \o StripL(x.b, p.b)))
StrReplaceTrailing(x, p, r) ==
  IF ~Is(x, "b") \/ ~Is(p, "b") \/ ~Is(r, "b") THEN Err(TAtom("function_clause"))
  ELSE IF p.b = <<>> THEN StrUnsup
  ELSE Ok(TBin(StripR(x.b, p.b) \o Times(r.b, CountR(x.b, p.b))))
\* String.downcase/2, upcase/2: the modes that are the same for ASCII
StrReplaceSuffix(x, p, r) ==
  IF ~Is(x, "b") \/ ~Is(p, "b") \/ ~Is(r, "b") THEN Err(TAtom("function_clause"))
  ELSE Ok(IF IsSuffix(p.b, x.b) THEN TBin(SubSeq(x.b, 1, Len(x.b) - Len(p.b)) \o r.b) ELSE x)
BinSplit(x, p) == IF Is(x, "b") /\ Pat(p)
                  THEN LET i == FindSub(x.b, p.b)
                       IN  Ok(IF i = 0 THEN BinList(<<x.b>>)
                              ELSE BinList(<<SubSeq(x.b, 1, i - 1),
                                             SubSeq(x.b, i + Len(p.b), Len(x.b))>>))
                  ELSE StrUnsup
BinSplit3(x, p, opts) == IF opts = Nil THEN BinSplit(x, p)
                         ELSE IF opts = TList(<<TAtom("global")>>) THEN StrSplit(x, p)
                         ELSE StrUnsup
StrReplace(x, p, r) == IF Is(x, "b") /\ Pat(p) /\ Is(r, "b") THEN Ok(TBin(ReplaceAll(x.b, p.b, r.b)))
                       ELSE StrUnsup
\* (white space that is not ASCII is trimmed too on the BEAM: text with
\* such bytes stops the check)
StrTrim(x)      == IF ~Is(x, "b") THEN Err(TAtom("function_clause"))
                   ELSE IF ~Ascii(x.b) THEN StrUnsup ELSE Ok(TBin(TrimR(TrimL(x.b))))
StrTrimL(x)     == IF ~Is(x, "b") THEN Err(TAtom("function_clause"))
                   ELSE IF ~Ascii(x.b) THEN StrUnsup ELSE Ok(TBin(TrimL(x.b)))
StrTrimR(x)     == IF ~Is(x, "b") THEN Err(TAtom("function_clause"))
                   ELSE IF ~Ascii(x.b) THEN StrUnsup ELSE Ok(TBin(TrimR(x.b)))
StrTrim2(x, p)  == IF Is(x, "b") /\ Pat(p) THEN Ok(TBin(StripR(StripL(x.b, p.b), p.b))) ELSE StrUnsup
StrTrimL2(x, p) == IF Is(x, "b") /\ Pat(p) THEN Ok(TBin(StripL(x.b, p.b))) ELSE StrUnsup
StrTrimR2(x, p) == IF Is(x, "b") /\ Pat(p) THEN Ok(TBin(StripR(x.b, p.b))) ELSE StrUnsup
StrStartsWith(x, p) == IF Is(x, "b") /\ PatsOk(p) THEN Ok(Bool(\E q \in Pats(p) : IsPrefix(q, x.b)))
                       ELSE StrUnsup
StrEndsWith(x, p)   == IF Is(x, "b") /\ PatsOk(p) THEN Ok(Bool(\E q \in Pats(p) : IsSuffix(q, x.b)))
                       ELSE StrUnsup
StrContains(x, p)   == IF Is(x, "b") /\ PatsOk(p)
                       THEN Ok(Bool(\E q \in Pats(p) : q = <<>> \/ FindSub(x.b, q) > 0))
                       ELSE StrUnsup
RECURSIVE Utf8Points(_, _)
Utf8Points(x, gla_off) == IF gla_off = Len(x.b) THEN <<>>
                      ELSE <<Utf8Val(x, gla_off)>> \o Utf8Points(x, gla_off + Utf8Len(x, gla_off))
RECURSIVE Utf8All(_, _)
Utf8All(x, gla_off) == gla_off = Len(x.b) \/ (Utf8Ok(x, gla_off) /\ Utf8All(x, gla_off + Utf8Len(x, gla_off)))
StrValid(x) == IF Is(x, "b") THEN Ok(Bool(Utf8All(x, 0))) ELSE Err(TAtom("function_clause"))
StrToCharlist(x) == IF Is(x, "b") /\ Utf8All(x, 0) THEN Ok(TList(Utf8Points(x, 0))) ELSE StrUnsup
\* binary:at/2, binary:replace/3 (the first occurrence)
BinAt(x, i) == IF Is(x, "b") /\ Is(i, "i") /\ i.i >= 0 /\ i.i < Len(x.b)
               THEN Ok(TInt(x.b[i.i + 1])) ELSE Err(TAtom("badarg"))
BinLast(x) == IF Is(x, "b") /\ x.b # <<>> THEN Ok(TInt(x.b[Len(x.b)])) ELSE Err(TAtom("badarg"))
BinFirst(x) == IF Is(x, "b") /\ x.b # <<>> THEN Ok(TInt(x.b[1])) ELSE Err(TAtom("badarg"))
BinReplaceFirst(x, p, r) ==
  IF ~Is(x, "b") \/ ~Is(r, "b") THEN Err(TAtom("badarg"))
  ELSE IF ~Is(p, "b") THEN StrUnsup
  ELSE IF p.b = <<>> THEN Err(TAtom("badarg"))
  ELSE LET i == FindSub(x.b, p.b)
       IN  IF i = 0 THEN Ok(x)
           ELSE Ok(TBin(SubSeq(x.b, 1, i - 1) \o r.b \o SubSeq(x.b, i + Len(p.b), Len(x.b))))
\* List.Chars.to_charlist/1 for a string or a list
ToCharlist(x) == IF Is(x, "b") THEN StrToCharlist(x) ELSE IF IsList(x) THEN Ok(x) ELSE StrUnsup
\* binary:match/2 with one pattern that is a binary: {Start, Length} or nomatch
\* binary:matches/2: every occurrence, none overlapping another
RECURSIVE MatchesFrom(_, _, _)
MatchesFrom(s, p, gla_off) ==
  LET i == FindSub(s, p)
  IN  IF i = 0 THEN <<>>
      ELSE <<TTup(<<TInt(gla_off + i - 1), TInt(Len(p))>>)>>
           \o MatchesFrom(SubSeq(s, i + Len(p), Len(s)), p, gla_off + i - 1 + Len(p))
BinMatches(x, p) ==
  IF ~Is(x, "b") THEN Err(TAtom("badarg"))
  ELSE IF ~Is(p, "b") THEN StrUnsup
  ELSE IF p.b = <<>> THEN Err(TAtom("badarg"))
  ELSE Ok(TList(MatchesFrom(x.b, p.b, 0)))
BinMatch(x, p) ==
  IF ~Is(x, "b") THEN Err(TAtom("badarg"))
  ELSE IF ~Is(p, "b") THEN StrUnsup
  ELSE IF p.b = <<>> THEN Err(TAtom("badarg"))
  ELSE LET i == FindSub(x.b, p.b)
       IN  IF i = 0 THEN Ok(TAtom("nomatch"))
           ELSE Ok(TTup(<<TInt(i - 1), TInt(Len(p.b))>>))
\* Integer.parse/1: a sign, digits, and what follows them
RECURSIVE DigitRun(_)
DigitRun(s) == IF s # <<>> /\ Head(s) >= 48 /\ Head(s) <= 57 THEN 1 + DigitRun(Tail(s)) ELSE 0
IntegerParse(x) ==
  IF ~Is(x, "b") THEN Err(TAtom("function_clause"))
  ELSE LET gla_signed == x.b # <<>> /\ (x.b[1] = 45 \/ x.b[1] = 43)
           gla_clauseBody   == IF gla_signed THEN Tail(x.b) ELSE x.b
           n      == DigitRun(gla_clauseBody)
           v      == DigitsInt(SubSeq(gla_clauseBody, 1, n))
           val    == IF gla_signed /\ x.b[1] = 45 THEN 0 - v ELSE v
       IN  IF n = 0 THEN Ok(TAtom("error"))
           ELSE IF val < MinInt \/ val > MaxInt THEN Err(IntOverflow)
           ELSE Ok(TTup(<<TInt(val), TBin(SubSeq(gla_clauseBody, n + 1, Len(gla_clauseBody)))>>))

\* Time units: parts per second. The native unit is the millisecond here.
UnitPps(u) == CASE u = TAtom("second") -> 1
                [] u = TAtom("millisecond") -> 1000
                [] u = TAtom("microsecond") -> 1000000
                [] u = TAtom("nanosecond") -> 1000000000
                [] u = TAtom("native") -> 1000
                [] Is(u, "i") /\ u.i > 0 -> u.i
                [] OTHER -> 0
\* Add two nonnegative quotient/remainder pairs, checking the result
\* before multiplying or adding anything too large for TLC's integer.
ScaleAdd(a, b, d, limit) ==
  IF a = <<>> \/ b = <<>> THEN <<>>
  ELSE LET gla_carry == a[2] >= d - b[2]
           gla_rem == IF gla_carry THEN a[2] - (d - b[2]) ELSE a[2] + b[2]
       IN IF a[1] > limit - b[1] - (IF gla_carry THEN 1 ELSE 0) THEN <<>>
          ELSE <<a[1] + b[1] + (IF gla_carry THEN 1 ELSE 0), gla_rem>>
RECURSIVE ScaleTime(_, _, _, _, _)
ScaleTime(n, a, gla_acc, d, limit) ==
  IF n = 0 THEN gla_acc
  ELSE ScaleTime(n \div 2, ScaleAdd(a, a, d, limit),
                 IF n % 2 = 1 THEN ScaleAdd(a, gla_acc, d, limit) ELSE gla_acc, d, limit)
ConvertTime(v, from, to) ==
  IF ~IsInt(v) \/ UnitPps(from) = 0 \/ UnitPps(to) = 0 THEN Err(TAtom("badarg"))
  ELSE LET gla_src == UnitPps(from)
           gla_dst == UnitPps(to)
           gla_size == IF v.i < 0 THEN -v.i ELSE v.i
           limit == IF v.i < 0 THEN -MinInt ELSE MaxInt
       IN IF gla_src % gla_dst = 0 THEN InRange(v.i \div (gla_src \div gla_dst))
          ELSE IF gla_dst % gla_src = 0 THEN
            IF gla_size > limit \div (gla_dst \div gla_src) THEN Err(IntOverflow) ELSE InRange(v.i * (gla_dst \div gla_src))
          ELSE LET gla_qr == ScaleTime(gla_dst, <<gla_size \div gla_src, gla_size % gla_src>>, <<0, 0>>, gla_src, limit)
               IN IF gla_qr = <<>> THEN Err(IntOverflow)
                  ELSE IF v.i >= 0 THEN InRange(gla_qr[1])
                  ELSE IF gla_qr[1] = limit /\ gla_qr[2] > 0 THEN Err(IntOverflow)
                  ELSE InRange(-gla_qr[1] - (IF gla_qr[2] > 0 THEN 1 ELSE 0))

\* orelse / andalso called as functions: the second argument is a value
BifOrElse(a, b)  == IF a = True THEN Ok(True) ELSE IF a = False THEN Ok(b)
                    ELSE Err(TTup(<<TAtom("badarg"), a>>))
BifAndAlso(a, b) == IF a = False THEN Ok(False) ELSE IF a = True THEN Ok(b)
                    ELSE Err(TTup(<<TAtom("badarg"), a>>))
\* the arguments of apply/2,3 as a sequence
ArgList(x) == IF IsList(x) THEN Ok(x) ELSE Err(TAtom("badarg"))

\* the decimal digits of an integer, as bytes
RECURSIVE Digits(_)
Digits(n) == IF n < 10 THEN <<48 + n>> ELSE Digits(n \div 10) \o <<48 + (n % 10)>>
IntBytes(n) == IF n < 0 THEN <<45>> \o Digits(0 - n) ELSE Digits(n)
IntToBin(x)  == IF Is(x, "i") THEN Ok(TBin(IntBytes(x.i))) ELSE Err(TAtom("badarg"))
\* Kernel.Utils.raise/1: a binary is a RuntimeError, an exception is itself.
\* (A module held in a variable is its exception([]), anything else an
\* ArgumentError whose message is made with inspect: not in the model.)
UtilsRaise(x) == IF Is(x, "b") THEN Ok(Exc("Elixir.RuntimeError", x.b))
                 ELSE IF Is(x, "m") /\ TAtom("__exception__") \in DOMAIN x.m
                         /\ TAtom("__struct__") \in DOMAIN x.m THEN Ok(x)
                 ELSE Err(Unsupported(-11))
\* raise/3 returns badarg for a malformed class or stack trace.
StackLoc(x) == IsList(x) \/ IsImp(x)
StackEntry(x) == \/ IsTup(x, 4) /\ IsAtom(Elem(x, 1)) /\ IsAtom(Elem(x, 2)) /\ StackLoc(Elem(x, 4))
                 \/ IsTup(x, 3) /\ IsAtom(Elem(x, 1)) /\ IsAtom(Elem(x, 2))
                 \/ IsTup(x, 3) /\ IsFun(Elem(x, 1)) /\ StackLoc(Elem(x, 3))
                 \/ IsTup(x, 2) /\ IsFun(Elem(x, 1))
ValidRaise(c, gla_trace) == /\ c \in {TAtom("error"), TAtom("exit"), TAtom("throw")}
                        /\ IsList(gla_trace) /\ \A i \in 1..Len(gla_trace.l) : StackEntry(gla_trace.l[i])
\* what `after` takes; anything else is the error timeout_value
TimeoutOk(t) == t = TAtom("infinity") \/ (Is(t, "i") /\ t.i >= 0)
\* node/1: of a pid or a reference (one node)
NodeOf(x) == IF Is(x, "p") \/ Is(x, "r") THEN Ok(TAtom("nonode@nohost")) ELSE Err(TAtom("badarg"))
GuardErr(r) == IF r = IntOverflow
               THEN Assert(FALSE, "GLA_OVERFLOW integer bound exceeded inside a guard")
               ELSE IF IsUnsupported(r)
               THEN Assert(FALSE, "GLA_UNSUPPORTED code reached inside a guard")
               ELSE FALSE
\* does a receive clause take the message, when working that out failed? An
\* error of the program's is no; what the model cannot say stops the check
GlaRecvErr(r, gla_text) == IF RawReason(r) = IntOverflow
               THEN Assert(FALSE, "GLA_OVERFLOW integer bound exceeded inside a receive clause")
               ELSE IF IsUnsupported(RawReason(r)) THEN Assert(FALSE, gla_text)
               ELSE FALSE

-----------------------------------------------------------------------------
(* BIFs. Each returns Ok(term) or Err(reason). *)
\* a function or a %Stream{}: enumerated through the Enumerable protocol
LazyEnum(x) == IsFun(x) \/ (IsMap(x) /\ HasKey(x, TAtom("__struct__"))
                                     /\ x.m[TAtom("__struct__")] \in
                                          {TAtom("Elixir.Stream"), TAtom("Elixir.GlaPlus.Models.TaskStream")})

(* Floats are exact fractions n/d in lowest terms, d > 0: TLC has no    *)
(* reals and its integers have 32 bits, so the 53 bits of a double do not  *)
(* fit. What comes of this: 0.1 + 0.2 is 0.3 here, and a result that       *)
(* depends on how a double is rounded differs from the BEAM's. Numerators  *)
(* and denominators beyond FltMax stop the check (inconclusive).           *)
TFlt(n, d) == [fn |-> n, fd |-> d]
IsFlt(x)   == DOMAIN x = {"fd", "fn"}
IsNum(x)   == IsInt(x) \/ IsFlt(x)
NumN(x)    == IF IsInt(x) THEN x.i ELSE x.fn
NumD(x)    == IF IsInt(x) THEN 1 ELSE x.fd
FltMax     == 30000
IntAbs(n)  == IF n < 0 THEN 0 - n ELSE n
RECURSIVE Gcd(_, _)
Gcd(a, b)  == IF b = 0 THEN a ELSE Gcd(b, a % b)
FltFits(x) == IntAbs(NumN(x)) <= FltMax /\ NumD(x) <= FltMax
Flt(n, d)  == LET g  == Gcd(IntAbs(n), IntAbs(d))
                  gla_nn == (IF d < 0 THEN 0 - n ELSE n) \div g
                  gla_dd == IntAbs(d) \div g
              IN  IF IntAbs(gla_nn) > FltMax \/ gla_dd > FltMax THEN Err(IntOverflow) ELSE Ok(TFlt(gla_nn, gla_dd))
FltOp(a, b, n, d) == IF ~IsNum(a) \/ ~IsNum(b) THEN Err(TAtom("badarith"))
                     ELSE IF ~FltFits(a) \/ ~FltFits(b) THEN Err(IntOverflow)
                     ELSE Flt(n, d)
BifAdd(a, b) == IF IsInt(a) /\ IsInt(b) THEN InRange(a.i + b.i)
                ELSE FltOp(a, b, NumN(a) * NumD(b) + NumN(b) * NumD(a), NumD(a) * NumD(b))
BifSub(a, b) == IF IsInt(a) /\ IsInt(b) THEN InRange(a.i - b.i)
                ELSE FltOp(a, b, NumN(a) * NumD(b) - NumN(b) * NumD(a), NumD(a) * NumD(b))
BifMul(a, b) == IF IsInt(a) /\ IsInt(b) THEN InRange(a.i * b.i)
                ELSE IF IsNum(a) /\ IsNum(b) /\ ((NumN(a) = 0 /\ NumN(b) < 0) \/ (NumN(b) = 0 /\ NumN(a) < 0))
                     THEN Err(Unsupported(-18))
                ELSE FltOp(a, b, NumN(a) * NumN(b), NumD(a) * NumD(b))
\* A / B: always a float
BifFDiv(a, b) == IF ~IsNum(a) \/ ~IsNum(b) \/ NumN(b) = 0 THEN Err(TAtom("badarith"))
                 ELSE IF NumN(a) = 0 /\ NumN(b) < 0 THEN Err(Unsupported(-18))
                 ELSE FltOp(a, b, NumN(a) * NumD(b), NumD(a) * NumN(b))
BifIsFloat(a)  == Ok(Bool(IsFlt(a)))
BifIsNumber(a) == Ok(Bool(IsNum(a)))
\* Comparisons with an integer literal that TLC cannot represent (the
\* compiler's big_compare/2, step 217). Every number of the model is nearer to
\* zero, and a number is before all other terms. gla_up: the literal is
\* positive. (The value is looked at in GlaIsBig as well: one that is such a
\* literal itself has to stop the check.)
GlaBelowBig(gla_v, gla_up) == IsNum(gla_v) /\ gla_up
GlaIsBig(gla_v) == IsNum(gla_v) /\ FALSE
BifFloat(a) == IF IsFlt(a) THEN Ok(a) ELSE IF IsInt(a) THEN Flt(a.i, 1) ELSE Err(TAtom("badarg"))
\* trunc towards zero, floor, ceil; round: halves away from zero
BifTrunc(a) == IF IsInt(a) THEN Ok(a) ELSE IF ~IsFlt(a) THEN Err(TAtom("badarg"))
               ELSE InRange(IF a.fn >= 0 THEN a.fn \div a.fd ELSE 0 - ((0 - a.fn) \div a.fd))
BifFloor(a) == IF IsInt(a) THEN Ok(a) ELSE IF ~IsFlt(a) THEN Err(TAtom("badarg"))
               ELSE InRange(a.fn \div a.fd)
BifCeil(a)  == IF IsInt(a) THEN Ok(a) ELSE IF ~IsFlt(a) THEN Err(TAtom("badarg"))
               ELSE InRange(0 - ((0 - a.fn) \div a.fd))
BifRound(a) == IF IsInt(a) THEN Ok(a) ELSE IF ~IsFlt(a) THEN Err(TAtom("badarg"))
               ELSE InRange(IF a.fn >= 0 THEN (2 * a.fn + a.fd) \div (2 * a.fd)
                            ELSE 0 - ((2 * (0 - a.fn) + a.fd) \div (2 * a.fd)))
BifDiv(a, b) == IF IsInt(a) /\ IsInt(b) /\ b.i # 0
                THEN InRange(IF (a.i >= 0) = (b.i > 0)
                             THEN a.i \div b.i
                             ELSE -((-a.i) \div b.i))
                ELSE Err(TAtom("badarith"))
BifNeg(a)    == IF IsInt(a) THEN InRange(-a.i)
                ELSE IF a = TFlt(0, 1) THEN Err(Unsupported(-18))
                ELSE IF IsFlt(a) THEN Ok(TFlt(0 - a.fn, a.fd)) ELSE Err(TAtom("badarith"))

(* =:= is the same term. == also holds for an integer and a float of the   *)
(* same value, wherever they are in a tuple, a list or the values of a map *)
(* (the keys of a map are compared as =:= does).                           *)
BifEqExact(a, b) == Ok(Bool(a = b))
BifNeExact(a, b) == Ok(Bool(a # b))
NumEq(a, b)  == IF IsNum(a) /\ IsNum(b) /\ (IsFlt(a) \/ IsFlt(b))
                THEN NumN(a) * NumD(b) = NumN(b) * NumD(a) ELSE a = b
RECURSIVE TermEqv(_, _)
TermEqv(a, b) ==
  IF a = b THEN TRUE
  ELSE IF IsNum(a) /\ IsNum(b) THEN NumEq(a, b)
  ELSE IF IsTuple(a) /\ IsTuple(b)
  THEN Len(a.t) = Len(b.t) /\ \A i \in 1..Len(a.t) : TermEqv(a.t[i], b.t[i])
  ELSE IF IsList(a) /\ IsList(b)
  THEN Len(a.l) = Len(b.l) /\ \A i \in 1..Len(a.l) : TermEqv(a.l[i], b.l[i])
  ELSE IF IsImp(a) /\ IsImp(b)
  THEN /\ Len(a.il) = Len(b.il) /\ TermEqv(a.it, b.it)
       /\ \A i \in 1..Len(a.il) : TermEqv(a.il[i], b.il[i])
  ELSE IF IsMap(a) /\ IsMap(b)
  THEN DOMAIN a.m = DOMAIN b.m /\ \A k \in DOMAIN a.m : TermEqv(a.m[k], b.m[k])
  ELSE FALSE
BifEq(a, b)  == Ok(Bool(TermEqv(a, b)))
BifNe(a, b)  == Ok(Bool(~TermEqv(a, b)))

BifNot(a)    == IF IsBool(a) THEN Ok(Bool(a = False)) ELSE Err(TAtom("badarg"))
BifAnd(a, b) == IF IsBool(a) /\ IsBool(b) THEN Ok(Bool(a = True /\ b = True)) ELSE Err(TAtom("badarg"))
BifOr(a, b)  == IF IsBool(a) /\ IsBool(b) THEN Ok(Bool(a = True \/ b = True)) ELSE Err(TAtom("badarg"))

BifIsInteger(a) == Ok(Bool(IsInt(a)))
BifIsAtom(a)    == Ok(Bool(IsAtom(a)))
BifIsBoolean(a) == Ok(Bool(IsBool(a)))
BifIsTuple(a)   == Ok(Bool(IsTuple(a)))
BifIsList(a)    == Ok(Bool(IsList(a) \/ IsImp(a)))
BifIsMap(a)     == Ok(Bool(IsMap(a)))
BifIsPid(a)     == Ok(Bool(IsPid(a)))
BifIsBinary(a)  == Ok(Bool(Is(a, "b")))
\* (the identifier of an unnamed ETS table is a reference too)
BifIsReference(a) == Ok(Bool(IsRef(a) \/ Is(a, "e")))
BifIsFunction(a) == Ok(Bool(IsFun(a)))
BifIsFunction2(a, n) == IF ~(IsInt(n) /\ n.i >= 0) THEN Err(TAtom("badarg"))
                        ELSE Ok(Bool(IsFun(a) /\ a.f[2] = n.i))
\* fun_info(Fun, arity); the other items are not in the model
BifFunInfo(f, gla_item) == IF ~IsFun(f) THEN Err(TAtom("badarg"))
                       ELSE IF gla_item = TAtom("arity") THEN Ok(TTup(<<gla_item, TInt(f.f[2])>>))
                       ELSE Err(Unsupported(-10))

BifElement(i, x) == IF IsInt(i) /\ IsTuple(x) /\ i.i >= 1 /\ i.i <= Len(x.t)
                    THEN Ok(x.t[i.i]) ELSE Err(TAtom("badarg"))
BifSetElement(i, x, v) == IF IsInt(i) /\ IsTuple(x) /\ i.i >= 1 /\ i.i <= Len(x.t)
                          THEN Ok(TTup([x.t EXCEPT ![i.i] = v])) ELSE Err(TAtom("badarg"))
BifRem(a, b)     == IF IsInt(a) /\ IsInt(b) /\ b.i # 0
                    THEN LET m == (IF a.i < 0 THEN 0 - a.i ELSE a.i) % (IF b.i < 0 THEN 0 - b.i ELSE b.i)
                         IN  Ok(TInt(IF a.i < 0 THEN 0 - m ELSE m))
                    ELSE Err(TAtom("badarith"))
BifAbs(a)        == IF IsInt(a) THEN InRange(IF a.i < 0 THEN 0 - a.i ELSE a.i)
                    ELSE IF IsFlt(a) THEN Ok(TFlt(IntAbs(a.fn), a.fd)) ELSE Err(TAtom("badarg"))
BifDeleteElement(i, x) ==
  IF IsInt(i) /\ IsTuple(x) /\ i.i >= 1 /\ i.i <= Len(x.t)
  THEN Ok(TTup(SubSeq(x.t, 1, i.i - 1) \o SubSeq(x.t, i.i + 1, Len(x.t))))
  ELSE Err(TAtom("badarg"))
BifAppendElement(x, v) == IF IsTuple(x) THEN Ok(TTup(Append(x.t, v))) ELSE Err(TAtom("badarg"))
BifInsertElement(i, x, v) ==
  IF IsInt(i) /\ IsTuple(x) /\ i.i >= 1 /\ i.i <= Len(x.t) + 1
  THEN Ok(TTup(SubSeq(x.t, 1, i.i - 1) \o <<v>> \o SubSeq(x.t, i.i, Len(x.t))))
  ELSE Err(TAtom("badarg"))
BifMakeTuple(n, v) == IF IsInt(n) /\ n.i >= 0 THEN Ok(TTup([j \in 1..n.i |-> v]))
                      ELSE Err(TAtom("badarg"))
BifXor(a, b) == IF IsBool(a) /\ IsBool(b) THEN Ok(Bool(a # b)) ELSE Err(TAtom("badarg"))
\* binary:copy/2
RECURSIVE RepSeq(_, _)
RepSeq(q, n) == IF n = 0 THEN <<>> ELSE q \o RepSeq(q, n - 1)
BinCopyN(x, n) == IF Is(x, "b") /\ IsInt(n) /\ n.i >= 0 THEN Ok(TBin(RepSeq(x.b, n.i)))
                  ELSE Err(TAtom("badarg"))
\* integer_to_binary/2 and integer_to_list/2: digits in a base from 2 to 36
RECURSIVE BaseDigits(_, _), BitOp(_, _, _)
BaseDigit(d) == IF d < 10 THEN 48 + d ELSE 55 + d
BaseDigits(n, b) == IF n < b THEN <<BaseDigit(n)>>
                    ELSE BaseDigits(n \div b, b) \o <<BaseDigit(n % b)>>
BaseBytes(n, b) == IF n < 0 THEN <<45>> \o BaseDigits(0 - n, b) ELSE BaseDigits(n, b)
BaseOk(x, b) == Is(x, "i") /\ Is(b, "i") /\ b.i >= 2 /\ b.i <= 36
IntToBinBase(x, b) == IF BaseOk(x, b) THEN Ok(TBin(BaseBytes(x.i, b.i))) ELSE Err(TAtom("badarg"))
IntToListBase(x, b) ==
  IF BaseOk(x, b)
  THEN LET bs == BaseBytes(x.i, b.i) IN Ok(TList([i \in 1..Len(bs) |-> TInt(bs[i])]))
  ELSE Err(TAtom("badarg"))
\* band, bor, bxor, bsl, bsr on integers that are not negative (two's
\* complement is not modelled: a negative operand stops the check)
BitOp(op, a, b) ==
  IF a = 0 /\ b = 0 THEN 0
  ELSE LET x == a % 2
           y == b % 2
           gla_bit == IF op = "and" THEN x * y
                  ELSE IF op = "or" THEN (IF x + y > 0 THEN 1 ELSE 0)
                  ELSE (IF x # y THEN 1 ELSE 0)
       IN  gla_bit + 2 * BitOp(op, a \div 2, b \div 2)
BifBit(op, a, b) == IF ~IsInt(a) \/ ~IsInt(b) THEN Err(TAtom("badarith"))
                    ELSE IF a.i < 0 \/ b.i < 0 THEN Err(Unsupported(-9))
                    ELSE InRange(BitOp(op, a.i, b.i))
\* (the model has no ports)
BifIsPort(a) == Ok(False)
BifBnot(a)   == IF IsInt(a) THEN InRange(0 - a.i - 1) ELSE Err(TAtom("badarith"))
\* integer_to_list/1, list_to_integer/1: the binary's functions, on a list
\* of characters
BifIntToList(x) == IF Is(x, "i") THEN Ok(TList([i \in 1..Len(IntBytes(x.i)) |-> TInt(IntBytes(x.i)[i])]))
                   ELSE Err(TAtom("badarg"))
CharBytes(x) == [i \in 1..Len(x.l) |-> x.l[i].i]
IsChars(x)   == IsList(x) /\ \A i \in 1..Len(x.l) : IsByte(x.l[i])
BifListToInt(x) == IF IsChars(x) THEN BifBinaryToInteger(TBin(CharBytes(x))) ELSE Err(TAtom("badarg"))
\* Process.set_label/1: a name for tools that look at processes
SetLabel(x) == Ok(TAtom("ok"))
BifBand(a, b) == BifBit("and", a, b)
BifBor(a, b)  == BifBit("or", a, b)
BifBxor(a, b) == BifBit("xor", a, b)
BifBsl(a, n) == IF ~IsInt(a) \/ ~IsInt(n) THEN Err(TAtom("badarith"))
                ELSE IF a.i < 0 \/ n.i < 0 \/ n.i > 62 THEN Err(Unsupported(-9))
                ELSE InRange(a.i * Pow2(n.i))
BifBsr(a, n) == IF ~IsInt(a) \/ ~IsInt(n) THEN Err(TAtom("badarith"))
                ELSE IF a.i < 0 \/ n.i < 0 THEN Err(Unsupported(-9))
                ELSE IF n.i > 62 THEN Ok(TInt(0))
                ELSE Ok(TInt(a.i \div Pow2(n.i)))
BifListToTuple(x) == IF IsList(x) THEN Ok(TTup(x.l)) ELSE Err(TAtom("badarg"))
BifTupleToList(x) == IF IsTuple(x) THEN Ok(TList(x.t)) ELSE Err(TAtom("badarg"))
BifIsRecord(x, tag, n) == IF ~IsAtom(tag) \/ ~IsInt(n) THEN Err(TAtom("badarg"))
                          ELSE Ok(Bool(IsTuple(x) /\ Len(x.t) = n.i /\ n.i >= 1 /\ x.t[1] = tag))
BifTupleSize(x)  == IF IsTuple(x) THEN Ok(TInt(Len(x.t))) ELSE Err(TAtom("badarg"))
BifHd(x)         == IF IsCons(x) THEN Ok(Hd(x)) ELSE Err(TAtom("badarg"))
BifTl(x)         == IF IsCons(x) THEN Ok(Tl(x)) ELSE Err(TAtom("badarg"))
BifIsRecord29(x, tag, n) == IF IsAtom(tag) /\ IsAtom(n) THEN Ok(False) ELSE BifIsRecord(x, tag, n)
SendOpts(opts) == IF IsList(opts) /\ \A i \in 1..Len(opts.l) : opts.l[i] \in {TAtom("nosuspend"), TAtom("noconnect")}
                  THEN Ok(True) ELSE Err(TAtom("badarg"))
BifLength(x)     == IF IsList(x) THEN Ok(TInt(Len(x.l))) ELSE Err(TAtom("badarg"))
BifCons(h, x)    == IF IsList(x) THEN Ok(TList(<<h>> \o x.l))
                    ELSE IF IsImp(x) THEN Ok(TImp(<<h>> \o x.il, x.it))
                    ELSE Ok(TImp(<<h>>, x))

(* Maps as finite functions from terms to terms. *)
EmptyMap == TMap(<<>>)
\* TLC's function override keeps the left value for a key in both domains.
MapPutRaw(m, k, v) == TMap((k :> v) @@ m.m)
BifMapPut(k, v, m) == IF IsMap(m) THEN Ok(MapPutRaw(m, k, v))
                      ELSE Err(TTup(<<TAtom("badmap"), m>>))
BadKey(k, gla_moduleName, op, args) ==
  Err(WithTrace(TTup(<<TAtom("badkey"), k>>),
        TList(<<TTup(<<TAtom(gla_moduleName), TAtom(op), TList(args), Nil>>)>>)))
MapExactUpdate(k, v, m) == IF ~IsMap(m) THEN Err(TTup(<<TAtom("badmap"), m>>))
                         ELSE IF ~HasKey(m, k) THEN Err(TTup(<<TAtom("badkey"), k>>))
                         ELSE Ok(MapPutRaw(m, k, v))
BifMapUpdate(k, v, m) == IF IsMap(m) /\ ~HasKey(m, k) THEN BadKey(k, "maps", "update", <<k, v, m>>)
                         ELSE MapExactUpdate(k, v, m)
BifMapGet(k, m) == IF ~IsMap(m) THEN Err(TTup(<<TAtom("badmap"), m>>))
                   ELSE IF ~HasKey(m, k) THEN BadKey(k, "erlang", "map_get", <<k, m>>)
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
\* proc_lib:hibernate(M, F, A): the process goes on in M:F(A) with nothing
\* of its caller left. `o` is the first step of that call; the frames it
\* pushed itself stay, every other frame of the process goes.
Become(o) ==
  [x \in DOMAIN o \cup {"reset"} |->
     IF x = "reset" THEN (IF "push" \in DOMAIN o THEN Len(o.push) ELSE 0) ELSE o[x]]
\* the result of code without effects, as an outcome
AsOutcome(r, h, loc) == IF r.ok THEN ORet(r.v, r.h, loc)
                        ELSE ORaise(ErrClass(r), r.v, ErrHeap(r, h), loc)
\* nothing but the end of a step: what follows is a step of its own
OYield(k, env, h, loc)          == [tag |-> "yield", k |-> k, env |-> env, h |-> h, loc |-> loc]
\* gen:do_for_proc/2: {X, node()} is X, whatever that is. (GenServer.whereis/1
\* has no such clause.)
RECURSIVE GlaGenTo(_, _)
GlaGenTo(x, h) == IF IsTup(x, 2) /\ x.t[2] = h.site /\ ~IsAtom(x.t[1]) THEN GlaGenTo(x.t[1], h) ELSE x
\* tmo: the call's timeout; mfa: what the exit reason of a failed call
\* names, {Module, call, Args}
OCallT(to, req, tmo, gla_mfa, k, env, h, loc) ==
  [tag |-> "call", to |-> IF IsTup(gla_mfa, 3) /\ gla_mfa.t[1] = TAtom("Elixir.GenServer") THEN to ELSE GlaGenTo(to, h), req |-> req, tmo |-> tmo, mfa |-> gla_mfa,
   k |-> k, env |-> env, h |-> h, loc |-> loc]
OCall(to, req, k, env, h, loc)  ==
  OCallT(to, req, TAtom("infinity"), TAtom("call"), k, env, h, loc)
OCast(to, req, k, env, h, loc)  == [tag |-> "cast", to |-> to, req |-> req,
                                    k |-> k, env |-> env, h |-> h, loc |-> loc]
OSend(to, msg, k, env, h, loc)  == [tag |-> "send", to |-> to, msg |-> msg,
                                    k |-> k, env |-> env, h |-> h, loc |-> loc]
OMultiSend(to, msg, k, env, h, loc) == [tag |-> "send", to |-> to, msg |-> msg, noconnect |-> TRUE,
                                        k |-> k, env |-> env, h |-> h, loc |-> loc]
\* send/3: gla_nc, was noconnect given? The value (ok, or noconnect without
\* a link: GlaNoLink in the kernel) is read from gla_choice.
GlaOSendOpts(to, msg, opts, k, env, h, loc) ==
  [tag |-> "send", to |-> to, msg |-> msg,
   gla_nc |-> \E i \in 1..Len(opts.l) : opts.l[i] = TAtom("noconnect"),
   k |-> k, env |-> [x \in DOMAIN env \cup {"gla_choice"} |->
                       IF x = "gla_choice" THEN TAtom("ok") ELSE env[x]], h |-> h, loc |-> loc]
\* gen:reply/2. A tag [alias | Ref] or [[alias | Ref] | _] says where the
\* reply goes, whatever is in front of it. Else it is a send to what is in
\* front: a pid, or a name, whose errors are caught (gla_soft).
GlaTagAlias(t) == IF IsImp(t) /\ t.il = <<TAtom("alias")>> /\ IsRef(t.it) THEN {t.it.r}
                  ELSE IF IsImp(t) /\ IsImp(t.il[1]) /\ t.il[1].il = <<TAtom("alias")>> /\ IsRef(t.il[1].it) THEN {t.il[1].it.r}
                  ELSE {}
OReply(from, val, k, env, h, loc) ==
  LET gla_reply(f) == [tag |-> "reply", from |-> f, val |-> val, k |-> k, env |-> env, h |-> h, loc |-> loc]
  IN  IF ~IsTup(from, 2) THEN gla_reply(from)
      ELSE IF GlaTagAlias(from.t[2]) # {}
      THEN gla_reply(TTup(<<TPid((CHOOSE r \in GlaTagAlias(from.t[2]) : TRUE)[1]), from.t[2]>>))
      ELSE IF IsPid(from.t[1]) THEN gla_reply(from)
      ELSE [tag |-> "send", to |-> from.t[1], msg |-> TTup(<<from.t[2], val>>), gla_soft |-> TRUE,
            k |-> k, env |-> env, h |-> h, loc |-> loc]
\* the outcome of a process whose name is not, or no longer, registered: its
\* end is that of a server without a name
GlaNameGone(o) == [x \in DOMAIN o \cup {"gla_nameless"} |-> IF x = "gla_nameless" THEN TRUE ELSE o[x]]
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
