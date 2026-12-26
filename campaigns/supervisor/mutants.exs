# elixir mutants.exs OUT_DIR
#
# Copies of the installed supervisor.erl with one thing broken (or, for
# fixed_*, repaired), one directory for each. Nobody loads them: a check
# reads them through ebin:. The edits are for the source of OTP 28.
[out] = System.argv()
path = Path.join(to_string(:code.lib_dir(:stdlib)), "src/supervisor.erl")
source = File.read!(path)

restarting_clause = fn call ->
  "handle_call({#{call}_child, Id}, _From, State) ->\n    case find_child(Id, State) of\n\t{ok, Child} when Child#child.pid =:= undefined ->"
end

# after a start that failed, everybody who waits for a start is `restarting`
mark_pending =
  {"\t    {{try_again, FailedId}, set_pid(NewPid,FailedId,NChildren)}",
   """
   \t    {Ids, Db} = set_pid(NewPid,FailedId,NChildren),
   \t    Wait = fun(_, #child{pid = undefined} = C) -> C#child{pid = ?restarting(undefined)};
   \t              (_, C) -> C
   \t           end,
   \t    {{try_again, FailedId}, {Ids, maps:map(Wait, Db)}}\
   """}

mutants = [
  # one restart fewer, or more, than max_restarts: 1
  limit_lower: [
    {"#state{intensity=0}) -> \n    {terminate, State};",
     "#state{intensity=I0}) when I0 =< 1 -> \n    {terminate, State};"}
  ],
  limit_higher: [
    {"when NR < min(I, ?DIRTY_RESTART_LIMIT)", "when NR =< min(I, ?DIRTY_RESTART_LIMIT)"}
  ],
  # a start that fails ends the supervisor at once
  gives_up_on_failure: [{"\t\t    {ok,NState2};\n", "\t\t    {shutdown,NState2};\n"}],
  # a restart after a start that failed does not count
  failures_free: [
    {"\t    case restart(Child,State) of",
     "\t    case restart(Child,State#state{restarts=[],nrestarts=0}) of"}
  ],
  # a restart is forgotten 5 s late
  no_window: [{"when Restart < Treshold ->", "when Restart < Treshold - 5 ->"}],
  # the end of a child is not looked at
  end_ignored: [
    {"        {ok, Child} ->\n\t    do_restart(Reason, Child, State);",
     "        {ok, #child{pid = P}} when P =/= Pid ->\n\t    do_restart(Reason, #child{}, State);\n        {ok, _} ->\n\t    {ok, State};"}
  ],

  # the first child is stopped first, at the end and for a restart
  stops_in_start_order: [
    {"    terminate_children(State#state.children, State#state.name).",
     "    {Ids, Db} = State#state.children,\n    terminate_children({lists:reverse(Ids), Db}, State#state.name)."}
  ],
  restarts_in_start_order: [
    {"    Children1 = terminate_children(Children, SupName),\n",
     "    {Ids0, Db0} = Children,\n    {Ids1, Db1} = terminate_children({lists:reverse(Ids0), Db0}, SupName),\n    Children1 = {lists:reverse(Ids1), Db1},\n"}
  ],
  # the supervisor ends and does not stop its children
  no_stop: [
    {"    terminate_children(State#state.children, State#state.name).", "    _ = State,\n    ok."}
  ],
  start_failure_leaves: [
    {"                    _ = terminate_children(NChildren, SupName),\n",
     "                    _ = NChildren,\n"}
  ],
  # nobody is killed when the time is up; :infinity is 100 ms
  never_killed: [
    {"    after Time ->\n        exit(Pid, kill),",
     "    after Time ->\n        exit(Pid, shutdown),"}
  ],
  infinity_is_short: [
    {"    after Time ->\n        exit(Pid, kill),",
     "    after (if Time =:= infinity -> 100; true -> Time end) ->\n        exit(Pid, kill),"}
  ],
  # a child that has ended by itself is not looked for
  no_monitor: [
    {"    Mon = monitor(process, Pid),\n    exit(Pid, shutdown),",
     "    Mon = case is_process_alive(Pid) of true -> monitor(process, Pid); false -> make_ref() end,\n    exit(Pid, shutdown),"}
  ],
  # the link is taken away before the child has ended
  unlinks_first: [
    {"    Mon = monitor(process, Pid),\n    exit(Pid, shutdown),",
     "    Mon = monitor(process, Pid),\n    unlink(Pid),\n    exit(Pid, shutdown),"}
  ],

  # every strategy as :one_for_one
  only_itself: [
    {"\t    case restart(NState#state.strategy, Child, NState) of",
     "\t    case restart(one_for_one, Child, NState) of"}
  ],

  # auto_shutdown
  never_auto: [
    {"do_auto_shutdown(_Child, State=#state{auto_shutdown = any_significant}) ->\n    {shutdown, State};",
     "do_auto_shutdown(_Child, State=#state{auto_shutdown = any_significant}) ->\n    {ok, State};"}
  ],
  all_is_any: [
    {"\ttrue ->\n\t    {ok, State};\n\tfalse ->\n\t    {shutdown, State}",
     "\ttrue ->\n\t    {shutdown, State};\n\tfalse ->\n\t    {shutdown, State}"}
  ],
  insignificant_counts: [
    {"when not ?is_significant(Child) ->", "when not is_record(Child, child) ->"}
  ],
  transient_not_restarted: [
    {"when ?is_transient(Child) ->\n    ?report_error(child_terminated, Reason, Child, State#state.name),\n    restart(Child, State);",
     "when ?is_transient(Child) ->\n    ?report_error(child_terminated, Reason, Child, State#state.name),\n    do_auto_shutdown(Child, del_child(Child, State));"}
  ],
  terminate_counts: [
    {"            {reply, ok, del_child(Child, State), hibernate_after_action(State)};",
     "            {stop, shutdown, ok, del_child(Child, State)};"}
  ],
  restarting_is_down: [
    {"\t\t(_, #child{pid = undefined}) ->\n", "\t\t(_, #child{pid = P}) when not is_pid(P) ->\n"}
  ],

  # a terminated child keeps its entry
  still_a_child: [
    {"            {reply, ok, del_child(Child, State), hibernate_after_action(State)};",
     "            {reply, ok, State, hibernate_after_action(State)};"}
  ],
  # restart_child, delete_child and start_child do not look at the state
  restart_anyway: [
    {restarting_clause.("restart"),
     String.replace(
       restarting_clause.("restart"),
       " when Child#child.pid =:= undefined",
       " when is_record(Child, child)"
     )}
  ],
  delete_anyway: [
    {restarting_clause.("delete"),
     String.replace(
       restarting_clause.("delete"),
       " when Child#child.pid =:= undefined",
       " when is_record(Child, child)"
     )}
  ],
  start_anyway: [
    {"\t{ok, _OldChild} ->\n\t    {{error, already_present}, State}",
     "\t{ok, _OldChild} ->\n\t    {ok, NewPid} = do_start_child(State#state.name, Child, debug_report),\n\t    {{ok, NewPid}, State}"}
  ],

  # which_children and count_children
  shown_undefined: [
    {"                  {Id, restarting, ChildType, Mods};\n",
     "                  {Id, undefined, ChildType, Mods};\n"}
  ],
  ended_kept: [
    {"do_restart(normal, Child, State) ->\n    NState = del_child(Child, State),",
     "do_restart(normal, Child, State) ->\n    NState = State,"}
  ],

  # -- no mutants but repairs

  # milliseconds instead of whole seconds
  fixed_window: [
    {"[erlang:monotonic_time(second)|R]", "[erlang:monotonic_time(millisecond)|R]"},
    {"    Now = erlang:monotonic_time(second),", "    Now = erlang:monotonic_time(millisecond),"},
    {"    Treshold = Now - P,", "    Treshold = Now - P * 1000,"}
  ],
  # siblings that wait for a start are `restarting`; and if the child whose
  # start was to be tried again is gone, it is the turn of the next of them
  fixed_pending: [
    mark_pending,
    {"\t_ ->\n\t    {noreply,State, hibernate_after_action(State)}\n",
     """
     \t_ ->
     \t    {Ids, Db} = State#state.children,
     \t    case [I || I <- lists:reverse(Ids), is_tuple((maps:get(I, Db))#child.pid)] of
     \t\t[] ->
     \t\t    {noreply,State, hibernate_after_action(State)};
     \t\t[Next|_] ->
     \t\t    case restart(maps:get(Next, Db),State) of
     \t\t\t{ok, State1} -> {noreply, State1, hibernate_after_action(State)};
     \t\t\t{shutdown, State1} -> {stop, shutdown, State1}
     \t\t    end
     \t    end
     """}
  ]
]

includes =
  for {app, dir} <- [stdlib: "src", stdlib: "include", kernel: "include"],
      do: {:i, String.to_charlist(Path.join(to_string(:code.lib_dir(app)), dir))}

for {name, edits} <- mutants do
  changed =
    Enum.reduce(edits, source, fn {from, to}, text ->
      case String.split(text, from) do
        [a, b] -> a <> to <> b
        parts -> raise "#{name}: #{length(parts) - 1} places for #{inspect(from)}"
      end
    end)

  dir = Path.join(out, to_string(name))
  File.mkdir_p!(dir)
  erl = Path.join(dir, "supervisor.erl")
  File.write!(erl, changed)

  case :compile.file(String.to_charlist(erl), [:binary, :return, :debug_info | includes]) do
    {:ok, :supervisor, beam, _warnings} -> File.write!(Path.join(dir, "supervisor.beam"), beam)
    other -> raise "#{name}: #{inspect(other)}"
  end
end
