# elixir mutants.exs PRIV_DIR OUT_DIR
#
# Copies of GLA+'s priv directory with one rule of the gen_statem model in
# GlaKernel.tla broken, one directory for each. A check reads one of them when
# GLA_PRIV names it (check.exs does that); nothing else is changed.
[priv, out] = System.argv()
kernel = Path.join(priv, "tla/GlaKernel.tla")
source = File.read!(kernel)

mutants = [
  # ---- postponed and inserted events
  # the last postponed event is retried first
  post_reversed: [
    {"THEN Append(sm.post, [type |-> ctx.ev.type, content |-> ctx.ev.content])",
     "THEN <<[type |-> ctx.ev.type, content |-> ctx.ev.content]>> \\o sm.post"}
  ],
  # postponed events are retried before inserted ones
  post_before_next: [
    {"front   == nexts \\o (IF changed THEN post1 ELSE <<>>) \\o restq",
     "front   == (IF changed THEN post1 ELSE <<>>) \\o nexts \\o restq"}
  ],
  # inserted events come after what is in the queue
  next_last: [
    {"front   == nexts \\o (IF changed THEN post1 ELSE <<>>) \\o restq",
     "front   == (IF changed THEN post1 ELSE <<>>) \\o restq \\o nexts"}
  ],
  next_reversed: [
    {"nexts   == [i \\in 1..Len(nx) |-> [type |-> Elem(nx[i], 2), content |-> Elem(nx[i], 3)]]",
     "nexts   == [i \\in 1..Len(nx) |-> [type |-> Elem(nx[Len(nx) + 1 - i], 2), content |-> Elem(nx[Len(nx) + 1 - i], 3)]]"}
  ],
  next_lost: [
    {"front   == nexts \\o (IF changed THEN post1 ELSE <<>>) \\o restq",
     "front   == (IF changed THEN post1 ELSE <<>>) \\o restq"}
  ],
  # a new state does not retry
  never_retried: [
    {"front   == nexts \\o (IF changed THEN post1 ELSE <<>>) \\o restq",
     "front   == nexts \\o restq"}
  ],
  # ... nor forget the postponed event it retries
  retried_again: [
    {"post |-> IF changed THEN <<>> ELSE post1]", "post |-> post1]"}
  ],
  # the event is retried also when the state stays
  retried_in_same: [
    {"changed == gla_state # old /\\ ~init",
     "changed == (gla_state # old \\/ sys.sm[p].post # <<>>) /\\ ~init"}
  ],
  # postpone is not taken back
  unpost_ignored: [
    {"posted  == pset # {} /\\ ActPost(acts[CHOOSE i \\in pset : \\A j \\in pset : j <= i])",
     "posted  == \\E i \\in pset : ActPost(acts[i])"}
  ],
  postpone_ignored: [{"post1   == IF ~init /\\ posted\n", "post1   == IF FALSE\n"}],
  enter_unpost_ignored: [
    {"restq0  == IF enter /\\ ctx.posted > 0 /\\", "restq0  == IF enter /\\ ctx.posted > 99 /\\"}
  ],

  # ---- state enter calls
  # no enter call after repeat_state, or after a change of state
  repeat_is_keep: [
    {"gla_enters == f.kind = \"go\" /\\ SmEnters(p) /\\ (SmRepeats(v) \\/ (~enter /\\ (init \\/ changed)))",
     "gla_enters == f.kind = \"go\" /\\ SmEnters(p) /\\ (~enter /\\ (init \\/ changed))"}
  ],
  no_enter: [
    {"gla_enters == f.kind = \"go\" /\\ SmEnters(p)", "gla_enters == f.kind = \"go\" /\\ FALSE"}
  ],
  always_enter: [
    {"gla_enters == f.kind = \"go\" /\\ SmEnters(p) /\\ (SmRepeats(v) \\/ (~enter /\\ (init \\/ changed)))",
     "gla_enters == f.kind = \"go\" /\\ SmEnters(p) /\\ (SmRepeats(v) \\/ ~enter)"}
  ],
  # the timeouts of the callback start before the enter call (until step 202)
  timeouts_before_enter: [
    {"ta      == IF gla_enters THEN <<>> ELSE gla_all", "ta      == gla_own"}
  ],
  # a repeated enter call is given the state it is in as the old one; after an
  # exception in it terminate/3 is given the state and data of the last round;
  # the timeouts of the rounds before are lost; so is the postponed event
  loop_new_old: [{"ELSE IF gla_again THEN ctx.ev.content", "ELSE IF FALSE THEN ctx.ev.content"}],
  loop_prior_lost: [{"ELSE IF gla_again THEN ctx.prior", "ELSE IF FALSE THEN ctx.prior"}],
  loop_acts_lost: [
    {"gla_acts |-> IF gla_enters THEN gla_kept", "gla_acts |-> IF gla_enters THEN gla_own"}
  ],
  loop_unpost_lost: [
    {"IF enter THEN IF gla_unposted THEN 0 ELSE ctx.posted", "IF enter THEN 0"}
  ],
  # terminate/3 gets the new state after an exception in the enter call
  enter_prior_lost: [
    {"IF \"enter\" \\in DOMAIN ctx THEN ctx.prior ELSE st[p], lst)", "st[p], lst)"}
  ],
  # what an enter call may not do goes through
  enter_moves: [
    {"ELSE IF enter /\\ f.kind = \"go\" /\\ f.state # SmKeep /\\ f.state # Elem(st[p], 1)",
     "ELSE IF FALSE"}
  ],
  enter_acts: [
    {"[] enter /\\ (a = TAtom(\"postpone\") \\/ ActNext(a)) -> \"bad_state_enter_action_from_state_function\"",
     "[] FALSE -> \"\""}
  ],
  # ... or ends the machine with another reason (until step 202)
  enter_postpone_true: [
    {"[] enter /\\ ActPost(a) -> \"bad_action_from_state_function\"",
     "[] enter /\\ ActPost(a) -> \"bad_state_enter_action_from_state_function\""}
  ],
  enter_next_type: [
    {"(a = TAtom(\"postpone\") \\/ ActNext(a))",
     "(a = TAtom(\"postpone\") \\/ (ActNext(a) /\\ EventType(Elem(a, 2))))"}
  ],
  # the data of an enter call are lost
  enter_data_lost: [
    {"data == IF f.data = SmKeep THEN", "data == IF f.data = SmKeep \\/ enter THEN"}
  ],

  # ---- timeouts
  # an event does not cancel the event timeout
  event_timeout_stays: [
    {"base    == (IF enter THEN <<>> ELSE", "base    == (IF TRUE THEN <<>> ELSE"},
    {"~ \\/ ~enter /\\ t.ref = <<p, -2>>", "~ \\/ FALSE"}
  ],
  # a change of state does not cancel the state timeout
  state_timeout_stays: [
    {"\\o (IF changed THEN <<[ref |-> <<p, -1>>, nm |-> NoneT]>> ELSE <<>>)", ""},
    {"\\/ changed /\\ t.ref = <<p, -1>>", ""}
  ],
  # any event cancels it
  state_timeout_goes: [{"\\/ changed /\\ t.ref = <<p, -1>>", "\\/ ~enter /\\ t.ref = <<p, -1>>"}],
  # a change of state cancels the named ones too
  named_goes: [{"\\/ changed /\\ t.ref = <<p, -1>>", "\\/ changed"}],
  # timeouts of 0 come before the queue; in the other order; as timers
  zero_first: [{"[q    |-> front \\o zero,", "[q    |-> zero \\o front,"}],
  zero_reversed: [
    {"zero    == [i \\in 1..Len(zs) |-> [type |-> tm[zs[i]].ev, content |-> tm[zs[i]].msg,\n                                               zref |-> tm[zs[i]].ref, znm |-> tm[zs[i]].nm]]",
     "zero    == [i \\in 1..Len(zs) |-> LET z == zs[Len(zs) + 1 - i] IN [type |-> tm[z].ev, content |-> tm[z].msg,\n                                               zref |-> tm[z].ref, znm |-> tm[z].nm]]"}
  ],
  zero_is_timer: [
    {"LAMBDA i : tm[i].time = TInt(0) \\/ (isUp(i)", "LAMBDA i : (isUp(i)"},
    {"armed   == {t \\in news : IsInt(t.time) /\\ t.time.i > 0}",
     "armed   == {t \\in news : IsInt(t.time)}"}
  ],
  # the first of two timeouts of one kind counts
  first_wins: [
    {"LAMBDA i : ~\\E j \\in (i + 1)..Len(gla_tm) :", "LAMBDA i : ~\\E j \\in 1..(i - 1) :"}
  ],
  # update always finds nothing that runs
  update_is_zero: [
    {"runs(u) == /\\ ~\\E i \\in 1..Len(base)",
     "runs(u) == /\\ FALSE /\\ ~\\E i \\in 1..Len(base)"}
  ],
  # a timeout that has fired is not taken out of the mailbox
  fired_stays: [
    {"LET live(m) == ~(m.k = \"event\" /\\", "LET live(m) == ~(FALSE /\\ m.k = \"event\" /\\"}
  ],
  # any time is a time
  bad_time_ok: [
    {"[] ActTimer(a) /\\ ~ActTimeOk(a) /\\ ActTime(a) # TAtom(\"update\") -> \"bad_action_from_state_function\"",
     "[] FALSE -> \"\""}
  ],
  # a timeout is never due
  never_due: [{"armed   == {t \\in news : IsInt(t.time) /\\ t.time.i > 0}", "armed   == {}"}],

  # ---- replies
  only_first_reply: [
    {"more == IF reps = <<>> THEN <<>> ELSE Tail(reps)", "more == <<>>"}
  ],
  replies_reversed: [
    {"IN [i \\in 1..Len(rp) |-> <<ReplyDest(PidOf(Elem(Elem(rp[i], 2), 1)), TagRef(Elem(Elem(rp[i], 2), 2))),\n                             [k |-> \"reply\", ref |-> TagRef(Elem(Elem(rp[i], 2), 2)), val |-> Elem(rp[i], 3)]>>]",
     "IN [n \\in 1..Len(rp) |-> LET i == Len(rp) + 1 - n IN <<ReplyDest(PidOf(Elem(Elem(rp[i], 2), 1)), TagRef(Elem(Elem(rp[i], 2), 2))),\n                             [k |-> \"reply\", ref |-> TagRef(Elem(Elem(rp[i], 2), 2)), val |-> Elem(rp[i], 3)]>>]"}
  ],
  # the caller gets something else
  reply_value_lost: [
    {"SmParse(v, init) ==\n",
     "SmLost(x) == IF x = TInt(0) THEN x ELSE TAtom(\"lost\")\nSmParse(v, init) ==\n"},
    {"[k |-> \"reply\", ref |-> TagRef(Elem(Elem(rp[i], 2), 2)), val |-> Elem(rp[i], 3)]",
     "[k |-> \"reply\", ref |-> TagRef(Elem(Elem(rp[i], 2), 2)), val |-> SmLost(Elem(rp[i], 3))]"}
  ],
  # a call never gives up
  call_waits: [{"/\\ Calling(p) /\\ frame[p].wait.tmo /\\ ReplyIdx(p) = 0", "/\\ FALSE"}],
  # an action list with a bad action sends nothing
  bad_sends_nothing: [
    {"pre |-> replies(SubSeq(f.acts, 1, n - 1)),", "pre |-> <<>>,"}
  ],

  # ---- the end
  no_terminate: [
    {"  IF HasTerm(p)\n  THEN Local(p, mb, TermFrame(reason), s, lst)\n  ELSE /\\ status'",
     "  IF HasTerm(p) /\\ ~IsStatem(p)\n  THEN Local(p, mb, TermFrame(reason), s, lst)\n  ELSE /\\ status'"},
    {"ELSE IF HasTerm(p) /\\ ctx.k = \"statem\"", "ELSE IF FALSE"},
    {"IF HasTerm(p) /\\ ctx.k \\in ServerKinds \\cup {\"statem\"}",
     "IF HasTerm(p) /\\ ctx.k \\in ServerKinds"}
  ],
  # terminate/3 is given the stack trace too
  terminate_with_stack: [
    {"THEN Local(p, mb, TermFrameA(reason, arg), IF", "THEN Local(p, mb, TermFrame(reason), IF"}
  ],
  # the data of {:stop, reason, data} are lost
  stop_data_lost: [
    {"SmStop(r, d, a) == [kind |-> \"stop\", state |-> SmKeep, data |-> d,",
     "SmStop(r, d, a) == [kind |-> \"stop\", state |-> SmKeep, data |-> SmKeep,"}
  ],
  # every stop is a normal one
  stop_is_normal: [
    {"SmStop(r, d, a) == [kind |-> \"stop\", state |-> SmKeep, data |-> d, acts |-> SmActs(a), reason |-> r]",
     "SmStop(r, d, a) == [kind |-> \"stop\", state |-> SmKeep, data |-> d, acts |-> SmActs(a), reason |-> TAtom(\"normal\")]"}
  ],
  # the exit of the parent is a message like any other
  parent_is_nobody: [
    {"/\\ p \\in SpareSet /\\ sys.par[p] # \"noproc\"\n", "/\\ FALSE\n"}
  ],
  # a bad return stops the machine quietly
  bad_return_quiet: [
    {"ELSE SmBadR(\"bad_return_from_state_function\", v)",
     "ELSE SmStop(TAtom(\"normal\"), SmKeep, Nil)"}
  ],
  bad_init_quiet: [
    {"ELSE SmBadR(\"bad_return_from_init\", v))", "ELSE SmStop(TAtom(\"normal\"), SmKeep, Nil))"}
  ],
  # start_link does not hear that init/1 raised, only of the death
  init_error_untold: [
    {"ELSE IF ctx.k = \"sminit\" /\\ ~GlaViaPhase(ctx) /\\ arg # reason", "ELSE IF FALSE"}
  ],
  # ... nor the reason of an exit, nor what init/1 returned
  init_exit_untold: [
    {"go(TTup(<<TAtom(\"error\"), status[q].reason>>),",
     "go(TTup(<<TAtom(\"error\"), TAtom(\"lost\")>>),"}
  ],
  init_result_untold: [
    {"THEN <<SmAck(ctx, v)>>", "THEN <<SmAck(ctx, TTup(<<TAtom(\"error\"), TAtom(\"lost\")>>))>>"}
  ],
  # :gen_statem.stop/3 stops with another reason
  stop_reason_lost: [
    {"ELSE DoStop(p, m.reason, st[p], [mb EXCEPT",
     "ELSE DoStop(p, TAtom(\"lost\"), st[p], [mb EXCEPT"}
  ],
  # a process that an exit signal ends has another reason
  exit_signal_untold: [
    {"reason == IF gla_killed THEN TAtom(\"killed\") ELSE d[2]", "reason == TAtom(\"lost\")"}
  ],
  # {:next_event, type, _} takes any type
  any_event_type: [
    {"[] ActNext(a) /\\ ~EventType(Elem(a, 2)) -> \"bad_action_from_state_function\"",
     "[] FALSE -> \"\""}
  ],
  # a stop request is taken before the events of the machine's own queue
  stop_overtakes: [
    {"  /\\ sys.sm[p].q # <<>> \\/ mbox[p] # <<>>\n",
     "  /\\ sys.sm[p].q # <<>> \\/ mbox[p] # <<>>\n  /\\ sys.sm[p].q # <<>> => IF mbox[p] = <<>> THEN TRUE ELSE mbox[p][1].k # \"stop\"\n"}
  ],
  # a '$gen_call' without {pid, tag} is a message like any other
  odd_call_is_info: [
    {"[] m.k = \"oddcall\" -> [type |-> TTup(<<TAtom(\"call\"), m.from>>), content |-> m.req]",
     "[] m.k = \"oddcall\" -> [type |-> TAtom(\"info\"), content |-> TTup(<<TAtom(\"$gen_call\"), m.from, m.req>>)]"}
  ],
  # the weakest, for scenarios that no other one breaks: a cast has the type :info
  events_renamed: [
    {"[] m.k = \"cast\"  -> [type |-> TAtom(\"cast\"), content |-> m.req]",
     "[] m.k = \"cast\"  -> [type |-> TAtom(\"info\"), content |-> m.req]"}
  ]
]

File.rm_rf!(out)

for {name, edits} <- mutants do
  text =
    Enum.reduce(edits, source, fn {from, to}, text ->
      unless length(String.split(text, from)) == 2,
        do: raise("#{name}: expected one place with #{inspect(from)}")

      String.replace(text, from, to)
    end)

  dir = Path.join(out, to_string(name))
  File.mkdir_p!(dir)
  File.cp_r!(priv, dir)
  File.write!(Path.join(dir, "tla/GlaKernel.tla"), text)
end

IO.puts(:stderr, "#{length(mutants)} mutants in #{out}")
