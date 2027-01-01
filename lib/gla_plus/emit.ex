defmodule GlaPlus.Emit do
  @moduledoc """
  Builds the generated module `GlaCode` for a scenario: the process sets,
  name resolution, the compiled definitions, and the dispatch operators the
  kernel expects.
  """

  alias GlaPlus.Compiler

  # where the text says GlaCuts until the text is there
  @cuts "@GLA_CUTS@"
  @halts "@GLA_HALTS@"
  @global "@GLA_GLOBAL@"
  @pg_watch "@GLA_PG_WATCH@"
  @pg_ordered "@GLA_PG_ORDERED@"

  # GnLateCut in the kernel: what is not followed where GlaGlobal is FALSE
  @late_nodes "connect_all: true and no use of :global -- a list of nodes that one name server has sent another before a cut, and that is handled after it, connects nothing. Real nodes can connect again because of it (a cut while a node joins), and the order of what they then do may be one that this check does not have"

  # the segments a process that is started during the run begins with
  @started_segments ~w(gla_spawned gla_started gla_naming gla_naming_done gla_taken gla_unname
                       gla_unnamed gla_resolver)

  # ... under a name {:via, module, name} with a module of the scenario
  @via_segments ~w(gla_via gla_via_named gla_via_unname gla_via_unnamed)

  @doc "Returns `{tla_text, %Compiler{}}`."
  def code(scenario, opts \\ []) do
    Compiler.with_inputs(fn -> emit_code(scenario, opts) end)
  end

  defp emit_code(scenario, opts) do
    servers = scenario.servers
    clients = scenario.clients
    modules = scenario.modules

    compile = fn hof_dynamic ->
      Compiler.session(
        modules,
        fn ->
          server_parts =
            for {name, {mod, arg}} <- servers do
              {seg, env} = Compiler.entry_segment(mod, :init, [term(arg)])

              %{
                name: name,
                init: frame(seg, env, "init"),
                call: Compiler.entry_operator(mod, :handle_call, 3),
                cast: Compiler.entry_operator(mod, :handle_cast, 2),
                info: Compiler.entry_operator(mod, :handle_info, 2),
                # only when the module defines them itself
                cont:
                  if(Compiler.callback_kind(mod, :handle_continue, 2) == :user,
                    do: Compiler.entry_operator(mod, :handle_continue, 2)
                  ),
                term:
                  if(Compiler.callback_kind(mod, :terminate, 2) == :user,
                    do: Compiler.entry_operator(mod, :terminate, 2)
                  )
              }
            end

          client_parts =
            for {name, {mod, fun, args}} <- clients do
              {seg, env} = Compiler.entry_segment(mod, fun, Enum.map(args, &term/1))
              %{name: name, init: frame(seg, env, "script")}
            end

          statem_parts =
            for {name, {mod, arg}} <- scenario.statems do
              {seg, env} = Compiler.entry_segment(mod, :init, [term(arg)])

              %{
                name: name,
                init: frame(seg, env, "sminit"),
                event: statem_dispatch(mod),
                enter: state_enter?(mod),
                term3: statem_terminate(mod)
              }
            end

          # properties written in Elixir: a function of the view, compiled
          # like a callback (GlaPlus.Check writes the view)
          # ({Mod, :fun, args}: the view and then the arguments, written
          # out as a process's are)
          props =
            for {_kind, mod, fun, args} <- GlaPlus.Scenario.elixir_props(scenario) do
              {Compiler.entry_operator(mod, fun, 1 + length(args), frames: false),
               Enum.map(args, &term/1)}
            end

          # (the atoms of the view, so that they have a place in the order)
          for a <- GlaPlus.Check.view_atoms(scenario) ++ Keyword.keys(scenario.nodes),
              do: Compiler.literal!(a)

          {server_parts, client_parts, statem_parts, started_parts(modules, [], []), props}
        end,
        scenario.ebin,
        scenario.stubs,
        shared_ets: scenario.shared_ets,
        branches: opts[:branches],
        trace_ets: opts[:trace_ets],
        ets_steps: scenario.ets_steps,
        yield_after: scenario.yield_after,
        floats: scenario.floats,
        app_env: scenario.app_env,
        task_stream: scenario.task_stream,
        async_signals: scenario.async_signals,
        distributed: scenario.nodes != [],
        registry: scenario.registry,
        clock: scenario.clock,
        hof_dynamic: hof_dynamic,
        # (atoms in the arguments the scenario gives its processes can be
        # the names of functions that computed calls mean)
        # (and in what a law is given: the function it is to call)
        named:
          {scenario.servers, scenario.statems, scenario.clients, scenario.app_env,
           for({_, _, _, args} <- GlaPlus.Scenario.elixir_props(scenario), do: args)}
      )
    end

    # Stop the first pass at the first closure with effects. In the new
    # session a library call given a closure in a variable tests at run
    # time whether that closure has effects.
    {parts, compiled} =
      try do
        compile.(:probe)
      catch
        :gla_effect_closure -> compile.(true)
      end

    {server_parts, client_parts, statem_parts, {started, started_sm}, props} = parts

    # (a misspelt function, or the stub named where the function it
    # replaces is meant, would be a check without the steps asked for)
    for {m, f, a} <- scenario.yield_after,
        "yield_after: the return of #{inspect(m)}.#{f}/#{a} ends a step" not in compiled.assumptions do
      raise ArgumentError,
            "yield_after: #{inspect(m)}.#{f}/#{a} is not called by the code of the scenario " <>
              "(name the function as the code calls it; where a stub replaces it, not the stub)"
    end

    kinds = timer_kinds(scenario, compiled)
    spares = spares(scenario, compiled)

    names =
      Keyword.keys(servers) ++ Keyword.keys(scenario.statems) ++ Keyword.keys(clients) ++ spares

    text = """
    ------------------------------ MODULE GlaCode ------------------------------
    (* GENERATED by GLA+ from scenario #{inspect(scenario.name)}. Do not edit.  *)
    EXTENDS GlaTerm

    CONSTANTS #{Enum.join(names, ", ")}

    Procs   == {#{Enum.join(names, ", ")}}
    Servers == {#{Enum.join(Keyword.keys(servers), ", ")}}
    Clients == {#{Enum.join(Keyword.keys(clients), ", ")}}
    Statems == {#{Enum.join(Keyword.keys(scenario.statems), ", ")}}
    \\* what a process started during the run becomes, in this order
    Spares == <<#{Enum.join(spares, ", ")}>>
    KeepAlive == {#{Enum.join(scenario.keep_alive, ", ")}}
    GlaBothBatches == #{if scenario.ets_select == :both, do: "TRUE", else: "FALSE"}
    GlaPgByStart == #{if scenario.pg_order == :by_start, do: "TRUE", else: "FALSE"}
    GlaSharedEts == #{if scenario.shared_ets, do: "TRUE", else: "FALSE"}
    \\* crash points (ets_steps:, yield_after:, extra_steps_in:; see TabUsed)
    GlaOwnerEtsSteps == #{if scenario.ets_steps == :owner, do: "TRUE", else: "FALSE"}
    GlaStepProcs == #{step_procs(scenario, names)}
    GlaClock == #{if scenario.clock, do: "TRUE", else: "FALSE"}
    GlobalRetryDelays(attempt) ==
      LET limit == IF GlaClock THEN <<250, 500, 1000, 2000, 4000, 8000>>[attempt.i] ELSE 1
      IN Ok(TList([i \\in 1..limit |-> TInt(i)]))
    #{integer_key_order(scenario.bounds, compiled.integers)}
    #{node_definitions(scenario.nodes)}
    #{link_definitions(scenario)}
    #{boot_definitions(scenario)}
    GlaLifecycle == #{if scenario.lifecycle, do: "TRUE", else: "FALSE"}
    GlaClockQuiet == #{if scenario.clock == :quiet, do: "TRUE", else: "FALSE"}
    GlaOtp == #{:erlang.system_info(:otp_release)}
    GlaAsyncSignals == #{if scenario.async_signals, do: "TRUE", else: "FALSE"}
    GlaRegistrySource == #{if scenario.registry == :source, do: "TRUE", else: "FALSE"}
    ExpectExit == {#{Enum.map_join(expected_exits(scenario, names), ", ", fn {n, reason} -> "<<#{n}, #{term(reason)}>>" end)}}
    CatchSegs == {#{Enum.map_join(compiled.catch_segs, ", ", &Compiler.str/1)}}
    \\* the receives that take no message, and whether the steps of one node
    \\* are taken together (node_steps:; see GlaAlone in the kernel)
    GlaSleepSegs == {#{Enum.map_join(compiled.sleep_segs, ", ", &Compiler.str/1)}}
    GlaNodeSteps == #{if GlaPlus.Scenario.node_steps?(scenario), do: "TRUE", else: "FALSE"}
    \\* ... and a step that tells another node something goes first too
    GlaFarSteps == #{if GlaPlus.Scenario.far_steps?(scenario), do: "TRUE", else: "FALSE"}
    \\* whether the code can cut a link at all
    GlaCuts == #{@cuts}
    GlaHalts == #{@halts}
    \\* whether the code can use :global
    GlaGlobal == #{@global}
    \\* whether the code can subscribe to a scope of :pg or a group of it
    GlaPgWatched == #{@pg_watch}
    \\* ... and whether it gets a list of members whose order it can tell
    GlaPgOrdered == #{@pg_ordered}
    GlaPgEager == #{if System.get_env("GLA_PG_ORDER") == "eager", do: "TRUE", else: "FALSE"}

    Resolve(t) ==
      IF IsPid(t) /\\ PidOf(t) \\in Procs THEN PidOf(t)
    #{Enum.map_join(scenario.registered, "", fn n -> "  ELSE IF t = TAtom(#{Compiler.str(to_string(n))}) THEN #{n}\n" end)}  ELSE "noproc"

    \\* the name a process has from the scenario (registered:), else Nil
    StaticName(q) ==
    #{Enum.map_join(scenario.registered, "", fn n -> "  IF q = #{n} THEN TAtom(#{Compiler.str(to_string(n))}) ELSE\n" end)}  Nil

    #{order_definitions(names, compiled, scenario)}

    \\* Closures with effects run as process code: those that have effects
    \\* of their own, and those that call a captured closure that has.
    FunMFA(f) ==
      IF ~IsFun(f) THEN Err(TAtom("badarg"))
      #{Enum.map_join(for(f <- compiled.funs, f.mfa, do: f), "", fn f -> "ELSE IF f.f[1] = #{f.id} THEN Ok(#{Compiler.literal!(f.mfa)})\n      " end)}ELSE Ok(TTup(<<TAtom("erlang"), TAtom("apply"), TInt(2)>>))

    EffFuns == {#{compiled.funs |> Enum.filter(& &1.eff) |> Enum.map_join(", ", & &1.id)}}
    \\* A getter can return a closure with effects even when it has none.
    ProcFunSources == {#{compiled.funs |> Enum.filter(&(&1.eff or &1.store)) |> Enum.map_join(", ", & &1.id)}}
    WrapFuns == {#{compiled.funs |> Enum.filter(&(&1.pop && !&1.eff)) |> Enum.map_join(", ", & &1.id)}}
    \\* (a captured closure can be inside a tuple, a list or a map: the
    \\* {user, last, after} of Stream.transform, the funs of a %Stream{})
    RECURSIVE IsProcFun(_), HoldsProcFun(_)
    HoldsProcFun(v) ==
      \\/ IsFun(v) /\\ (v.f[1] \\in ProcFunSources \\/ \\E i \\in 1..Len(v.f[3]) : HoldsProcFun(v.f[3][i]))
      \\/ IsTuple(v) /\\ \\E i \\in 1..Len(v.t) : HoldsProcFun(v.t[i])
      \\/ IsList(v) /\\ \\E i \\in 1..Len(v.l) : HoldsProcFun(v.l[i])
      \\/ IsImp(v) /\\ (HoldsProcFun(v.it) \\/ \\E i \\in 1..Len(v.il) : HoldsProcFun(v.il[i]))
      \\/ IsMap(v) /\\ \\E k \\in DOMAIN v.m : HoldsProcFun(v.m[k]) \\/ HoldsProcFun(k)
    IsProcFun(f) ==
      IsFun(f) /\\ (f.f[1] \\in EffFuns \\/
                    (f.f[1] \\in WrapFuns /\\ \\E i \\in 1..Len(f.f[3]) : HoldsProcFun(f.f[3][i])))
    \\* ... and a closure that calls a closure it is given as an argument,
    \\* when that one has effects
    IsProcCall(f, args) ==
      IsProcFun(f) \\/ (IsFun(f) /\\ f.f[1] \\in WrapFuns /\\ \\E i \\in 1..Len(args) : HoldsProcFun(args[i]))
    \\* A closure handed to a function that calls it for the elements of a
    \\* list: the elements can be such closures
    MayProcFun(f) == HoldsProcFun(f) \\/ (IsFun(f) /\\ f.f[1] \\in WrapFuns)
    \\* A name or a link was read in code that is not cut into steps: for
    \\* BatchProbe more than one use, whatever else the step does.
    GlaUncut(r, h) == IF r.ok THEN OkH(r.v, [h EXCEPT !.uses = @ + 2]) ELSE r

    \\* Propagate a failed call inside a function or out of a process step.
    GlaError(r, h) == ErrC(ErrClass(r), r.v, ErrHeap(r, h))
    GlaRaise(r, h, loc) == ORaise(ErrClass(r), r.v, ErrHeap(r, h), loc)

    #{recursive_declarations(compiled)}

    #{File.read!(Path.join(GlaPlus.RunDir.priv(), "tla/GlaLib.inc"))}

    #{Enum.join(compiled.defs, "\n\n")}

    #{apply_fun(compiled)}

    \\* where a process started with spawn begins: it calls its closure
    gla_spawned(self, e, r, h) == ApplyFunP(self, e.f, <<>>, h)
    gla_resolver(self, e, r, h) == ApplyFunP(self, e.f, e.args, h)

    \\* A GenServer started during the run: its module is in h.mod.
    StartMods == {#{Enum.map_join(started, ", ", & &1.name)}}
    \\* gen_statem processes whose callback_mode has state_enter
    EnterStatems == {#{statem_parts |> Enum.filter(& &1.enter) |> Enum.map_join(", ", & &1.name)}}
    EnterSmMods == {#{started_sm |> Enum.filter(& &1.enter) |> Enum.map_join(", ", & &1.name)}}
    \\* ... and a gen_statem
    StartSmMods == {#{Enum.map_join(started_sm, ", ", & &1.name)}}
    gla_started(self, e, r, h) ==
      #{cases(Enum.map(started ++ started_sm, &"e.m = #{&1.name} -> #{&1.init}(self, e.a, h)"))}

    \\* ... under a global name on nodes: it registers itself first, and
    \\* removes the name when init/1 gives no server (GlaNaming)
    gla_naming(self, e, r, h) ==
      OSys("gn_register", <<e.n, TPid(self), TTup(<<TAtom("global"), TAtom("random_exit_name")>>)>>, "gla_naming_done", e, h, "")
    gla_naming_done(self, e, r, h) ==
      IF e.gla_choice = TAtom("pending") THEN OSys("gn_done", <<>>, "gla_naming_done", e, h, "")
      ELSE IF e.gla_choice = TAtom("yes") THEN gla_started(self, [m |-> e.m, a |-> e.a], r, h)
      ELSE OSys("gn_lookup", <<e.n>>, "gla_taken", [n |-> e.n], h, "")
    gla_taken(self, e, r, h) ==
      ORet(TTup(<<TAtom("error"), TTup(<<TAtom("already_started"), e.gla_choice>>)>>), h, "")
    gla_unname(self, e, r, h) == OSys("gn_remove", <<e.n>>, "gla_unnamed", e, h, "")
    gla_unnamed(self, e, r, h) ==
      IF e.gla_choice = TAtom("pending") THEN OSys("gn_done", <<>>, "gla_unnamed", e, h, "")
      ELSE [x \\in DOMAIN e.o \\cup {"h"} |-> IF x = "h" THEN h ELSE e.o[x]]

    #{via_started(compiled.via)}#{step(compiled.segments ++ @started_segments ++ if(compiled.via, do: @via_segments, else: []))}

    RecvMatch(self, pc, e, m, h) ==
      #{recv_cases(compiled.receives)}

    InitFrame(p) ==
      CASE #{Enum.map_join(server_parts ++ statem_parts ++ client_parts, "\n    [] ", &"p = #{&1.name} -> #{&1.init}")}

    \\* the scenario's properties that are Elixir functions, of the view (the
    \\* heap: no table, and the fields a step counts in, see Settle)
    #{props |> Enum.with_index(1) |> Enum.map_join("\n", fn {{op, args}, i} -> "GlaProp#{i}(self, v) == #{op}(#{Enum.join(["self", "v"] ++ args, ", ")}, [next |-> 0, tabs |-> <<>>, pd |-> <<>>, out |-> <<>>, uses |-> 0])" end)}

    HandleCall(p, req, from, s, h) ==
      #{dispatch(server_parts ++ started, :call, "req, from, s, h")}
    HandleCast(p, req, s, h) ==
      #{dispatch(server_parts ++ started, :cast, "req, s, h")}
    HandleInfo(p, msg, s, h) ==
      #{dispatch(server_parts ++ started, :info, "msg, s, h")}
    HandleEvent(p, type, content, gla_state, data, h) ==
      #{cases(Enum.map(statem_parts ++ started_sm, &"#{who(&1)} -> #{&1.event}"))}
    \\* handle_continue/2; a module without one fails as the BEAM does
    HandleContinue(p, arg, s, h) ==
      #{optional(server_parts ++ started, :cont, "arg, s, h", "ORaise(TAtom(\"error\"), TAtom(\"undef\"), h, \"handle_continue/2 is not defined\")")}
    \\* terminate/2 of the servers that define one
    \\* ... and terminate/3 of the state machines
    HasTerminate == {#{(Enum.filter(server_parts, & &1.term) ++ Enum.filter(statem_parts, & &1.term3)) |> Enum.map_join(", ", & &1.name)}}
    TermMods == {#{(Enum.filter(started, & &1.term) ++ Enum.filter(started_sm, & &1.term3)) |> Enum.map_join(", ", & &1.name)}}
    HandleTerminate(p, reason, s, h) ==
      #{terminates(server_parts ++ started, statem_parts ++ started_sm)}
    \\* Timers with a budget of their own, by where they are started
    \\* ("idle": the timeout a callback returns).
    TimerKinds == {#{Enum.map_join(kinds, ", ", fn {k, _} -> Compiler.str(k) end)}}
    KindBudget(k) ==
      #{if kinds == [], do: "0", else: "CASE " <> Enum.map_join(kinds, " [] ", fn {k, n} -> "k = #{Compiler.str(k)} -> #{n}" end) <> " [] OTHER -> 0"}
    =============================================================================
    """

    # (the kernel's call, where the code has one. FALSE is never unsafe:
    # then GlaFarOk fails for any link that goes, GlaFarNext)
    cuts = if String.contains?(text, ~s[OSys("disconnect"]), do: "TRUE", else: "FALSE"
    halts = if String.contains?(text, ~s[OSys("node_stop"]), do: "TRUE", else: "FALSE"
    global = if global?(text), do: "TRUE", else: "FALSE"
    pg_watch = if String.contains?(text, ~s[OSys("pg_watch"]), do: "TRUE", else: "FALSE"

    pg_ordered =
      if pg_watch == "TRUE" or String.contains?(text, ~s[OSys("pg_members"]),
        do: "TRUE",
        else: "FALSE"

    text =
      text
      |> String.replace(@cuts, cuts)
      |> String.replace(@halts, halts)
      |> String.replace(@global, global)
      |> String.replace(@pg_watch, pg_watch)
      |> String.replace(@pg_ordered, pg_ordered)

    late =
      if scenario.connect_all and cuts == "TRUE" and global == "FALSE",
        do: [@late_nodes],
        else: []

    {text, %{compiled | assumptions: compiled.assumptions ++ late}}
  end

  # A server with such a name registers it itself, before init/1, with the
  # functions of the module (GlaNaming in the kernel; GlaPlus.Prelude has
  # what they are called for).
  defp via_started(nil), do: ""

  defp via_started(via) do
    """
    gla_via(self, e, r, h) ==
      Push(#{via.register}(self, e.v, e.n, e.s, h), "gla_via_named", [m |-> e.m, a |-> e.a])
    gla_via_named(self, e, r, h) ==
      IF r = TAtom("yes") THEN gla_started(self, e, r, h)
      ELSE GlaNameGone(ORet(TTup(<<TAtom("error"), TTup(<<TAtom("already_started"), Elem(r, 2)>>)>>), h, ""))
    gla_via_unname(self, e, r, h) ==
      Push(#{via.unregister}(self, e.v, e.n, h), "gla_via_unnamed", [o |-> e.o])
    gla_via_unnamed(self, e, r, h) ==
      GlaNameGone([x \\in DOMAIN e.o \\cup {"h"} |-> IF x = "h" THEN h ELSE e.o[x]])

    """
  end

  # Whether the code can use :global: it has one of its operations, or the
  # atom, which a name {:global, name} of a server needs (gla_naming and
  # WhereisG are in every module).
  defp global?(text) do
    [before, rest] = String.split(text, "gla_naming(self, e, r, h) ==\n", parts: 2)
    [_, later] = String.split(rest, "Step(self, pc, e, r, h) ==\n", parts: 2)
    own = String.replace(before, ~s[Elem(x, 1) = TAtom("global")], "")
    own = String.replace(own, ~s[Elem(x, 1) # TAtom("global")], "")
    [own, later] |> Enum.any?(&(&1 =~ ~r/OSys\("g[nl]_|TAtom\("global"\)/))
  end

  # the processes that have the steps of ets_steps: and yield_after:
  defp step_procs(%{extra_steps_in: :all}, _names), do: "Procs"

  defp step_procs(%{extra_steps_in: only}, names) do
    case only -- names do
      [] ->
        "{#{Enum.join(only, ", ")}}"

      unknown ->
        raise ArgumentError,
              "extra_steps_in: #{inspect(unknown)} are not processes of the scenario (#{inspect(names)})"
    end
  end

  @doc """
  The names of the scenario's spare processes: what processes started
  during the run become. There are none when the program starts none.
  """
  def spares(scenario, compiled) do
    if compiled.spawns, do: spare_names(scenario), else: []
  end

  defp spare_names(scenario) do
    for i <- 1..Map.get(scenario.bounds, :max_spawns, 3)//1, do: :"spawned#{i}"
  end

  # Translation may stop at an unsupported operation before any spawn.
  # Such a child cannot exit and has no constant in the generated module.
  defp expected_exits(scenario, names) do
    Enum.filter(scenario.expect_exit, fn {name, _reason} ->
      cond do
        name in names ->
          true

        name in spare_names(scenario) ->
          false

        true ->
          raise ArgumentError, "expect_exit: #{inspect(name)} is not a process of the scenario"
      end
    end)
  end

  # Erlang's atom order for every atom the program can contain, and an
  # order on the scenario's processes (the real one depends on creation).
  # the modules whose code a scenario can run
  defp all_modules(scenario) do
    (scenario.modules ++
       for({_, {m, _}} <- scenario.servers ++ scenario.statems, do: m) ++
       for({_, {m, _, _}} <- scenario.clients, do: m))
    |> Enum.uniq()
  end

  defp node_definitions([]) do
    "GlaNodes == {}\nGlaInitialNode(p) == TAtom(\"nonode@nohost\")"
  end

  defp node_definitions(nodes) do
    arms =
      Enum.map_join(nodes, " [] ", fn {node, group} ->
        "p \\in {#{Enum.join(group, ", ")}} -> #{term(node)}"
      end)

    "GlaNodes == {#{Enum.map_join(nodes, ", ", fn {node, _} -> term(node) end)}}\n" <>
      "GlaInitialNode(p) == CASE #{arms} [] OTHER -> #{term(nodes |> List.last() |> elem(0))}"
  end

  # The links that are there at the start (every pair of nodes unless the
  # scenario says which), and whether a link is made when it is needed.
  defp link_definitions(scenario) do
    names = Keyword.keys(scenario.nodes)
    links = scenario.links || for a <- names, b <- names, a < b, do: {a, b}

    "GlaInitialLinks == {#{Enum.map_join(links, ", ", fn {a, b} -> "{#{term(a)}, #{term(b)}}" end)}}\n" <>
      "GlaConnectAll == #{if scenario.connect_all, do: "TRUE", else: "FALSE"}\n" <>
      "GlaAutoConnect == #{if scenario.auto_connect, do: "TRUE", else: "FALSE"}"
  end

  # The processes a node has when it starts again, start by start
  # (restart:); they are not there at the start of a run.
  defp boot_definitions(scenario) do
    arms =
      for node <- Enum.uniq(Keyword.keys(scenario.restart)) do
        starts =
          for {^node, procs} <- scenario.restart,
              do: "{#{Enum.join(Keyword.keys(procs), ", ")}}"

        "gla_n = #{term(node)} -> <<#{Enum.join(starts, ", ")}>>"
      end

    born = for {_node, procs} <- scenario.restart, {name, _} <- procs, do: name

    "GlaBoots == [gla_n \\in GlaNodes |-> #{if arms == [], do: "<<>>", else: "CASE " <> Enum.join(arms, " [] ") <> " [] OTHER -> <<>>"}]\n" <>
      "GlaBootSet == {#{Enum.join(born, ", ")}}"
  end

  # Large integer maps are hash tries. The traversal order of any subset
  # that is itself a hash trie is the order of its keys in the larger trie.
  defp integer_key_order(%{min_int: low, max_int: high}, literals) do
    {low, high} =
      if high - low < 4096 do
        {low, high}
      else
        first = max(low, min(-2048, high - 4095))
        {first, first + 4095}
      end

    extra = Enum.reject(literals, &(&1 in low..high))

    positions =
      (Enum.to_list(low..high) ++ extra)
      |> Map.new(&{&1, true})
      |> Map.keys()
      |> Enum.with_index()
      |> Map.new()

    ranks = Enum.map_join(low..high, ",", &Map.fetch!(positions, &1))
    other = Enum.map(extra, &"k = #{&1} -> #{Map.fetch!(positions, &1)}")

    missing =
      ~s|Assert(FALSE, "GLA_UNSUPPORTED large integer map outside the generated traversal ranks")|

    """
    GlaIntKeyBase == #{low}
    GlaIntKeyRanks == <<#{ranks}>>
    GlaOtherIntRank(k) == #{ranked(other, missing)}
    """
  end

  defp order_definitions(names, compiled, scenario) do
    module_atoms =
      Keyword.keys(scenario.nodes) ++
        Enum.flat_map(all_modules(scenario), &Compiler.module_atoms(&1, scenario.ebin))

    static =
      (Path.wildcard(Path.join(GlaPlus.RunDir.priv(), "tla/*")) |> Enum.map(&File.read!/1)) ++
        [Enum.join(compiled.defs, "\n")]

    atoms =
      static
      |> Enum.flat_map(
        &Regex.scan(~r/TAtom\("((?:[^"\\\\]|\\\\.)*)"\)/, &1, capture: :all_but_first)
      )
      |> List.flatten()
      |> Enum.map(
        &(&1
          |> String.replace("\\\"", "\"")
          |> String.replace("\\\\", "\\")
          |> GlaPlus.TLC.Value.decode_string()
          |> String.to_atom())
      )
      |> Kernel.++(compiled.atoms)
      |> Kernel.++(module_atoms)
      |> then(fn atoms ->
        # (registry: :source -- the names Registry makes for its tables
        # and its partition out of the registry's name, which can be any
        # atom of the program)
        if Process.get(:gla_registry) == :source do
          atoms ++
            for a <- Enum.uniq(compiled.atoms),
                not String.contains?(Atom.to_string(a), [" ", "$", "Partition"]),
                s <- ["KeyPartition0", "PIDPartition0"],
                do: Module.concat(a, s)
        else
          atoms
        end
      end)
      |> Enum.uniq()
      |> Enum.sort()

    # Compute the reverse index only for programs that build atoms from
    # bytes. If a call is missed, the compact table still has an exact
    # inverse, just slower. Custom TLA+ can refer to either table directly.
    tables =
      if scenario.props || scenario.refines != [] ||
           Enum.any?(compiled.defs, &(&1 =~ ~r/(?:List|Bin)To(?:Existing)?Atom/)) do
        atom_tables(atoms)
      else
        compact_atoms(atoms)
      end

    pid_arms = names |> Enum.with_index(1) |> Enum.map(fn {n, i} -> "p = #{n} -> #{i}" end)

    # '$1', '$2', ... are match specification variables
    ms_arms =
      for a <- atoms, [_, n] <- [Regex.run(~r/\A\$(0|[1-9][0-9]*)\z/, Atom.to_string(a))] do
        # ('$0' is a variable too: the numbers start at 1, 0 is "no variable")
        "s = #{Compiler.str(Atom.to_string(a))} -> #{String.to_integer(n) + 1}"
      end

    """
    #{tables}
    PidRank(p) ==
      CASE #{Enum.join(pid_arms ++ ["OTHER -> 0"], "\n    [] ")}

    MsVar(s) ==
      #{ranked(ms_arms, "0")}
    \\* is s a function of n arguments in a match specification of this OTP?
    GlaMsFun(s, n) ==
      #{ranked(match_spec_functions(atoms), "FALSE")}
    GlaCounterDefaultRow == #{if counter_default_row?(), do: "TRUE", else: "FALSE"}
    """
  end

  # Most programs only compare atoms. Keep every rank but look up
  # the bytes of a printable ASCII name one character at a time, only
  # when needed. For other names keep the UTF-8 bytes from the compiler.
  # The usual printed spelling is the name with a colon. Use inspect/1
  # itself for aliases, quoted atoms and all the exceptions.
  defp compact_atoms(atoms) do
    names = Enum.map(atoms, &Atom.to_string/1)
    ranks = for {s, i} <- Enum.with_index(names, 1), do: "(#{Compiler.str(s)} :> #{i})"

    alphabet = for s <- names, <<c <- s>>, c in 32..126, uniq: true, do: c
    chars = for c <- alphabet, do: "(#{Compiler.str(<<c>>)} :> #{c})"

    raw =
      for s <- names, not ascii_name?(s), do: "(#{Compiler.str(s)} :> #{Compiler.bytes(s)})"

    other =
      for atom <- atoms,
          s = Atom.to_string(atom),
          printed = inspect(atom),
          printed != ":" <> s,
          do: "(#{Compiler.str(s)} :> #{Compiler.bytes(printed)})"

    """
    GlaRanks == #{combine(ranks)}
    GlaAtomNames == DOMAIN GlaRanks
    GlaChars == #{combine(chars)}
    GlaRaw == #{combine(raw)}
    GlaPrinted == #{combine(other)}

    AtomRank(s) ==
      IF s \\in GlaAtomNames THEN GlaRanks[s]
      ELSE Assert(FALSE, "GLA_UNSUPPORTED order of an atom the compiler did not see")

    AtomBytes(s) ==
      IF s \\notin GlaAtomNames THEN Assert(FALSE, "GLA_UNSUPPORTED the name of an atom the compiler did not see")
      ELSE IF s \\in DOMAIN GlaRaw THEN GlaRaw[s]
      ELSE [glaI \\in 1..Len(s) |-> GlaChars[SubSeq(s, glaI, glaI)]]

    AtomInsp(s) ==
      IF s \\in DOMAIN GlaPrinted THEN GlaPrinted[s] ELSE <<58>> \\o AtomBytes(s)

    IsAtomName(bs) == \\E glaS \\in GlaAtomNames : AtomBytes(glaS) = bs

    BytesAtom(bs) ==
      IF IsAtomName(bs) THEN CHOOSE glaS \\in GlaAtomNames : AtomBytes(glaS) = bs
      ELSE Assert(FALSE, "GLA_UNSUPPORTED an atom made from a string that names no atom of the program")
    """
  end

  defp ascii_name?("~u" <> _), do: false
  defp ascii_name?(<<c, rest::binary>>) when c in 32..126, do: ascii_name?(rest)
  defp ascii_name?(s), do: s == ""

  defp atom_tables(atoms) do
    # A CASE over all atoms makes TLC interpret hundreds of comparisons
    # per lookup. Give it constant functions to evaluate once instead.
    # Write the byte sequence once. Most printed names are the same
    # bytes with a colon in front. Keep inspect/1's exact output for
    # quoted atoms, aliases and any other spelling.
    by_name =
      for {atom, rank} <- Enum.with_index(atoms, 1) do
        name = Atom.to_string(atom)
        bytes = Compiler.bytes(name)

        row =
          case inspect(atom) do
            ":" <> ^name -> "GlaColonAtom(#{rank}, #{bytes})"
            ^name -> "GlaBareAtom(#{rank}, #{bytes})"
            printed -> "<<#{rank}, #{bytes}, #{Compiler.bytes(printed)}>>"
          end

        "(#{Compiler.str(name)} :> #{row})"
      end

    by_bytes = for atom <- atoms, do: "GlaReverseAtom(#{Compiler.str(Atom.to_string(atom))})"

    """
    GlaColonAtom(i, b) == <<i, b, <<58>> \\o b>>
    GlaBareAtom(i, b) == <<i, b, b>>
    GlaAtoms == #{combine(by_name)}
    GlaAtomNames == DOMAIN GlaAtoms
    GlaReverseAtom(s) == GlaAtoms[s][2] :> s
    GlaAtomsByBytes == #{combine(by_bytes)}
    GlaAtomBytes == DOMAIN GlaAtomsByBytes

    AtomRank(s) ==
      IF s \\in GlaAtomNames THEN GlaAtoms[s][1]
      ELSE Assert(FALSE, "GLA_UNSUPPORTED order of an atom the compiler did not see")

    AtomBytes(s) ==
      IF s \\in GlaAtomNames THEN GlaAtoms[s][2]
      ELSE Assert(FALSE, "GLA_UNSUPPORTED the name of an atom the compiler did not see")

    AtomInsp(s) ==
      IF s \\in GlaAtomNames THEN GlaAtoms[s][3]
      ELSE Assert(FALSE, "GLA_UNSUPPORTED the name of an atom the compiler did not see")

    IsAtomName(bs) == bs \\in GlaAtomBytes

    BytesAtom(bs) ==
      IF IsAtomName(bs) THEN GlaAtomsByBytes[bs]
      ELSE Assert(FALSE, "GLA_UNSUPPORTED an atom made from a string that names no atom of the program")
    """
  end

  # Which atoms of the program name a function of match specifications, and
  # with how many arguments: asked of the BEAM, which refuses any other when
  # it compiles the specification. (and, or, andalso, orelse take any number
  # but none.)
  defp match_spec_functions(atoms) do
    table = :ets.new(:gla_match_spec, [])

    try do
      for atom <- atoms,
          name = Atom.to_string(atom),
          not String.starts_with?(name, "$"),
          arities = Enum.filter(0..4, &match_spec_function?(table, atom, &1)),
          arities != [] do
        test =
          if arities == [1, 2, 3, 4], do: "n >= 1", else: "n \\in {#{Enum.join(arities, ", ")}}"

        "s = #{Compiler.str(name)} -> #{test}"
      end
    after
      :ets.delete(table)
    end
  end

  defp match_spec_function?(table, atom, arity) do
    call = List.to_tuple([atom | List.duplicate(:"$1", arity)])
    :ets.select(table, [{{:"$1"}, [], [call]}]) == []
  rescue
    ArgumentError -> false
  end

  # Does ets:update_counter/4 refuse a default without the key's position
  # also when the key is there (OTP 29)?
  defp counter_default_row? do
    table = :ets.new(:gla_counter_default, [])
    :ets.insert(table, {:k, 1})

    try do
      :ets.update_counter(table, :k, 1, {})
      false
    rescue
      ArgumentError -> true
    after
      :ets.delete(table)
    end
  end

  # Balance the overrides so the parser's stack grows logarithmically.
  # (no entries: the function with no argument)
  defp combine([]), do: "<<>>"
  defp combine([one]), do: one

  defp combine(entries) do
    {left, right} = Enum.split(entries, div(length(entries), 2))
    "(#{combine(left)} @@\n#{combine(right)})"
  end

  defp ranked([], default), do: default

  defp ranked(arms, default),
    do: "CASE " <> Enum.join(arms ++ ["OTHER -> #{default}"], "\n    [] ")

  defp recursive_declarations(compiled) do
    ops = [{"ApplyFun", 4}, {"ApplyFunP", 4} | compiled.ops]

    Enum.map_join(ops, "\n", fn {name, n} ->
      "RECURSIVE #{name}(#{Enum.map_join(1..n//1, ", ", fn _ -> "_" end)})"
    end)
  end

  defp apply_fun(compiled) do
    arms =
      Enum.map(compiled.funs, fn f ->
        caps = for i <- 1..f.ncap//1, do: "f.f[3][#{i}]"
        args = for i <- 1..f.arity//1, do: "args[#{i}]"

        "f.f[1] = #{f.id} /\\ Len(args) = #{f.arity} -> #{f.op}(#{Enum.join(["self"] ++ caps ++ args ++ ["h"], ", ")})"
      end)

    body =
      if arms == [],
        do: "Err(TTup(<<TAtom(\"badfun\"), f>>))",
        else:
          "IF ~IsFun(f) THEN Err(TTup(<<TAtom(\"badfun\"), f>>))\n  ELSE CASE " <>
            Enum.join(
              arms ++ ["OTHER -> Err(TTup(<<TAtom(\"badarity\"), TTup(<<f, TList(args)>>)>>))"],
              "\n         [] "
            )

    procs = Enum.filter(compiled.funs, & &1.pop)

    parms =
      Enum.map(procs, fn f ->
        caps = for i <- 1..f.ncap//1, do: "f.f[3][#{i}]"
        args = for i <- 1..f.arity//1, do: "args[#{i}]"

        "f.f[1] = #{f.id} /\\ Len(args) = #{f.arity} -> #{f.pop}(#{Enum.join(["self"] ++ caps ++ args ++ ["h"], ", ")})"
      end)

    other = "AsOutcome(ApplyFun(self, f, args, h), h, \"\")"

    pbody =
      if parms == [],
        do: other,
        else: "CASE " <> Enum.join(parms ++ ["OTHER -> #{other}"], "\n      [] ")

    "\\* Calls a closure with a sequence of arguments.\nApplyFun(self, f, args, h) ==\n  #{body}\n\n" <>
      "\\* A closure called from process code: one with effects runs as process code.\n" <>
      "ApplyFunP(self, f, args, h) ==\n  #{pbody}"
  end

  defp state_enter?(mod) do
    Code.ensure_loaded(mod)
    function_exported?(mod, :callback_mode, 0) and :state_enter in List.wrap(mod.callback_mode())
  end

  # How a gen_statem's events reach its callback module, by callback mode:
  # one handle_event/4, or one function of arity 3 per state name.
  defp statem_dispatch(mod) do
    Code.ensure_loaded(mod)

    modes =
      if function_exported?(mod, :callback_mode, 0),
        do: List.wrap(mod.callback_mode()),
        else: raise(ArgumentError, "#{inspect(mod)} is not loaded or has no callback_mode/0")

    if :handle_event_function in modes do
      "#{Compiler.entry_operator(mod, :handle_event, 4)}(p, type, content, gla_state, data, h)"
    else
      arms =
        for {fun, 3} <- mod.module_info(:exports) do
          "gla_state = TAtom(#{Compiler.str(Atom.to_string(fun))}) -> " <>
            "#{Compiler.entry_operator(mod, fun, 3)}(p, type, content, data, h)"
        end

      "(CASE " <>
        Enum.join(
          arms ++
            [
              "OTHER -> ORaise(TAtom(\"error\"), IF IsAtom(gla_state) THEN TAtom(\"undef\") ELSE TAtom(\"badarg\"), h, \"\")"
            ],
          "\n       [] "
        ) <> ")"
    end
  end

  defp statem_terminate(mod),
    do:
      if(Compiler.callback_kind(mod, :terminate, 3) == :user,
        do: Compiler.entry_operator(mod, :terminate, 3)
      )

  # terminate/2 of a GenServer takes the state, terminate/3 of a gen_statem
  # the state and the data
  defp terminates(servers, statems) do
    arms =
      for(
        %{term: op} = part when op != nil <- servers,
        do: "#{who(part)} -> #{op}(p, reason, s, h)"
      ) ++
        for %{term3: op} = part when op != nil <- statems,
            do: "#{who(part)} -> #{op}(p, reason, Elem(s, 1), Elem(s, 2), h)"

    case arms do
      [] -> "ORet(TAtom(\"ok\"), h, \"\")"
      _ -> "CASE " <> Enum.join(arms, " [] ") <> " [] OTHER -> ORet(TAtom(\"ok\"), h, \"\")"
    end
  end

  # Callbacks a module may not have: the servers that have one, else `other`.
  defp optional(server_parts, key, args, other) do
    case Enum.filter(server_parts, &Map.fetch!(&1, key)) do
      [] ->
        other

      parts ->
        "CASE " <>
          Enum.map_join(parts, " [] ", &"#{who(&1)} -> #{Map.fetch!(&1, key)}(p, #{args})") <>
          " [] OTHER -> #{other}"
    end
  end

  # The scenario's timer budgets as {kind, budget}: `:idle`, or the end of
  # the place ("file.ex:line") where the timer is started.
  defp timer_kinds(scenario, compiled) do
    Enum.flat_map(scenario.timer_budgets, fn
      {:idle, n} ->
        [{"idle", n}]

      {key, n} ->
        case Enum.filter(compiled.timer_sites, &String.ends_with?(&1, to_string(key))) do
          [] ->
            raise ArgumentError,
                  "timer_budgets: no timer is started at #{inspect(key)}; timers are started at #{inspect(compiled.timer_sites)}"

          sites ->
            Enum.map(sites, &{&1, n})
        end
    end)
  end

  defp dispatch(server_parts, key, args) do
    cases(Enum.map(server_parts, &"#{who(&1)} -> #{Map.fetch!(&1, key)}(p, #{args})"))
  end

  # which process a part is for: one of the scenario's servers, or any
  # process started with the part's module
  defp who(%{mod: true, name: name}), do: "h.mod = #{name}"
  defp who(%{name: name}), do: "p = #{name}"

  # The callbacks of the modules started as GenServers during the run.
  # Compiling one can reach the start of another.
  defp started_parts(modules, done, done_sm) do
    servers = Compiler.start_mods(modules) -- Enum.map(done, & &1.module)
    statems = Compiler.start_statem_mods(modules) -- Enum.map(done_sm, & &1.module)

    case {servers, statems} do
      {[], []} ->
        {Enum.reverse(done), Enum.reverse(done_sm)}

      {[], [mod | _]} ->
        part = %{
          mod: true,
          module: mod,
          name: "TAtom(#{Compiler.str(Atom.to_string(mod))})",
          init: Compiler.entry_operator(mod, :init, 1),
          event: statem_dispatch(mod),
          enter: state_enter?(mod),
          term3: statem_terminate(mod)
        }

        started_parts(modules, done, [part | done_sm])

      {[mod | _], _} ->
        part = %{
          mod: true,
          module: mod,
          name: "TAtom(#{Compiler.str(Atom.to_string(mod))})",
          init: Compiler.entry_operator(mod, :init, 1),
          call: Compiler.entry_operator(mod, :handle_call, 3),
          cast: Compiler.entry_operator(mod, :handle_cast, 2),
          info: Compiler.entry_operator(mod, :handle_info, 2),
          cont:
            if(Compiler.callback_kind(mod, :handle_continue, 2) == :user,
              do: Compiler.entry_operator(mod, :handle_continue, 2)
            ),
          term:
            if(Compiler.callback_kind(mod, :terminate, 2) == :user,
              do: Compiler.entry_operator(mod, :terminate, 2)
            )
        }

        started_parts(modules, [part | done], done_sm)
    end
  end

  # TLC tries CASE arms in order. For a long program, first look up the
  # pc in constant sets, then try only the arms in the matching set.
  # Each inner CASE is total on its set. The outer retains the fallback
  # for an unknown pc.
  @step_group 24
  defp step(segments) when length(segments) <= 2 * @step_group do
    "Step(self, pc, e, r, h) ==\n  " <> cases(Enum.map(segments, &step_arm/1))
  end

  defp step(segments) do
    {sets, arms} =
      segments
      |> Enum.chunk_every(@step_group)
      |> Enum.with_index(fn group, i ->
        name = "GlaPc#{i}"
        set = Enum.map_join(group, ", ", &~s("#{&1}"))
        body = Enum.map_join(group, "\n          [] ", &step_arm/1)
        {"#{name} == {#{set}}", "pc \\in #{name} -> (CASE #{body})"}
      end)
      |> Enum.unzip()

    Enum.join(sets, "\n") <> "\nStep(self, pc, e, r, h) ==\n  " <> cases(arms)
  end

  defp step_arm(seg), do: ~s|pc = "#{seg}" -> #{seg}(self, e, r, h)|

  # A CASE needs at least one arm besides OTHER.
  defp recv_cases([]), do: "FALSE"

  defp recv_cases(receives) do
    arms = Enum.map(receives, fn {seg, test} -> "pc = \"#{seg}\" -> #{test}(self, e, m, h)" end)
    "CASE " <> Enum.join(arms ++ ["OTHER -> FALSE"], "\n    [] ")
  end

  defp cases([]), do: "OUnsup(0, \"\")"
  defp cases(arms), do: "CASE " <> Enum.join(arms ++ ["OTHER -> OUnsup(0, \"\")"], "\n    [] ")

  defp frame(seg, env, kind),
    do: "[pc |-> \"#{seg}\", env |-> #{env}, wait |-> [w |-> FALSE], ctx |-> [k |-> \"#{kind}\"]]"

  # Scenario arguments are Elixir terms; `{:pid, name}` stands for a process.
  # (a map, a struct: its keys and values, a pid wherever one is named)
  defp term(m) when is_map(m) and map_size(m) > 0 do
    if names_pid?(m) do
      "MapFromPairs(<<" <>
        Enum.map_join(:maps.to_list(m), ", ", fn {k, v} -> "<<#{term(k)}, #{term(v)}>>" end) <>
        ">>)"
    else
      Compiler.literal!(m)
    end
  end

  defp term({:pid, name}) when is_atom(name), do: "TPid(#{name})"

  defp term(t) when is_tuple(t) and tuple_size(t) > 0 and elem(t, 0) != :pid,
    do: "TTup(<<" <> (t |> Tuple.to_list() |> Enum.map_join(", ", &term/1)) <> ">>)"

  # (an improper list: its elements and its tail)
  defp term([_ | _] = l) do
    case proper(l, []) do
      {items, []} -> "TList(<<" <> Enum.map_join(items, ", ", &term/1) <> ">>)"
      {items, tail} -> "TImp(<<" <> Enum.map_join(items, ", ", &term/1) <> ">>, #{term(tail)})"
    end
  end

  defp term(t), do: Compiler.literal!(t)

  defp proper([h | t], acc), do: proper(t, [h | acc])
  defp proper(tail, acc), do: {Enum.reverse(acc), tail}

  defp names_pid?({:pid, name}) when is_atom(name), do: true
  defp names_pid?(t) when is_tuple(t), do: t |> Tuple.to_list() |> Enum.any?(&names_pid?/1)
  defp names_pid?([h | t]), do: names_pid?(h) or names_pid?(t)
  defp names_pid?(m) when is_map(m), do: m |> :maps.to_list() |> Enum.any?(&names_pid?/1)
  defp names_pid?(_), do: false
end
