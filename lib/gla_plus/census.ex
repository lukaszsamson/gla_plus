defmodule GlaPlus.Census do
  @moduledoc """
  Census of process code in compiled applications: which kinds of processes
  there are, and for each entry point (a behaviour callback, or a function
  with a `receive`) every construct or call the compiler does not handle,
  with the exact call.

  Unlike `GlaPlus.Survey` it knows more behaviours than GenServer and
  gen_statem, finds processes written with a bare `receive`, and detects
  the structural limit of the compiler: an effect inside a closure that is
  handed to a library function other than a loop the compiler knows.
  (Recursion with effects, `try` around effects and closures called by
  the application's own code are translated since step 16.)
  """

  alias GlaPlus.{Compiler, Loader, Survey}

  # Behaviours whose callbacks run in a process that holds state.
  @kinds %{
    GenServer => :gen_server,
    :gen_server => :gen_server,
    :gen_statem => :gen_statem,
    :gen_event => :gen_event,
    Supervisor => :supervisor,
    DynamicSupervisor => :supervisor,
    :supervisor => :supervisor,
    Phoenix.LiveView => :live_view,
    Phoenix.LiveComponent => :live_view,
    Phoenix.Channel => :channel,
    Phoenix.Socket.Transport => :transport,
    Phoenix.Tracker => :tracker,
    ThousandIsland.Handler => :handler,
    WebSock => :handler,
    :cowboy_stream => :handler,
    :cowboy_sub_protocol => :handler,
    :ranch_protocol => :handler,
    NimblePool => :pool,
    DBConnection => :db_connection,
    Postgrex.SimpleConnection => :db_connection,
    Postgrex.ReplicationConnection => :db_connection,
    Kino.JS.Live => :live_view,
    GenStage => :gen_stage,
    Broadway => :gen_stage,
    Oban.Worker => :worker
  }

  @known %{
    gen_server: [
      init: 1,
      handle_call: 3,
      handle_cast: 2,
      handle_info: 2,
      handle_continue: 2,
      terminate: 2
    ],
    gen_statem: [init: 1, handle_event: 4, terminate: 3],
    supervisor: [init: 1]
  }

  @doc """
  Collects one application. Returns `%{app, modules, procs, rows, uses}`:
  `rows` has one entry per entry point with the issues at module depth
  (`:local`, calls into other modules of the application counted as
  places for a stub) and at application depth (`:deep`).
  """
  def collect(app, ebin, opts \\ []) do
    mods =
      ebin
      |> Path.join("*.beam")
      |> Path.wildcard()
      |> Enum.map(&(&1 |> Path.basename(".beam") |> String.to_atom()))

    loaded =
      Enum.map(mods, fn mod ->
        def = load(mod, ebin)
        # test support is left out unless asked for
        {mod, if(def && opts[:tests], do: %{def | own: true}, else: def)}
      end)

    defs = for {mod, def} <- loaded, def != nil, into: %{}, do: {mod, def}

    appset = MapSet.new(Map.keys(defs))
    Process.put(:census, %{defs: defs, app: appset, info: %{}})

    rows =
      for {mod, def} <- defs, def.own, row <- entries(mod, def), do: analyse(row)

    uses =
      for {mod, def} <- defs, def.own, {name, _} <- def.funs, reduce: %{} do
        acc ->
          Enum.reduce(info({mod, elem(name, 0), elem(name, 1)}).uses, acc, fn u, acc ->
            Map.update(acc, u, MapSet.new([mod]), &MapSet.put(&1, mod))
          end)
      end

    %{
      app: app,
      version: version(ebin),
      modules: Enum.count(defs, fn {_, d} -> d.own end),
      # compiled without debug information: nothing is known about them
      unreadable: Enum.count(loaded, fn {_, def} -> def == nil end),
      rows: rows,
      uses: Map.new(uses, fn {k, v} -> {k, MapSet.size(v)} end)
    }
  end

  defp version(ebin) do
    with [file] <- Path.wildcard(Path.join(ebin, "*.app")),
         {:ok, [{:application, _, props}]} <- :file.consult(String.to_charlist(file)) do
      to_string(props[:vsn])
    else
      _ -> "?"
    end
  end

  defp load(mod, ebin) do
    with {:ok, core} <- Loader.core(mod, [ebin]),
         {:ok, bin} <- Loader.beam(mod, [ebin]),
         {:ok, {_, [compile_info: info]}} <- :beam_lib.chunks(bin, [:compile_info]) do
      source = to_string(info[:source] || "")

      funs =
        Map.new(:cerl.module_defs(core), fn {n, d} ->
          {{:cerl.fname_id(n), :cerl.fname_arity(n)}, d}
        end)

      behaviours =
        for {k, v} <- :cerl.module_attrs(core),
            :cerl.concrete(k) in [:behaviour, :behavior],
            b <- List.wrap(:cerl.concrete(v)),
            do: b

      %{
        funs: Map.new(funs, fn {k, d} -> {k, prune_logging(d)} end),
        exports:
          for(n <- :cerl.module_exports(core), do: {:cerl.fname_id(n), :cerl.fname_arity(n)}),
        behaviours: behaviours,
        source: source,
        # test support compiled into a test build is not the application
        own: not String.contains?(source, ["/test/", "/bench/", "/examples/", "/e2e/"])
      }
    else
      _ -> nil
    end
  end

  # The compiler takes Logger.__should_log__/2 to answer "no", so the code
  # that builds a log message is never translated. Drop it here too.
  defp prune_logging(def) do
    :cerl_trees.map(
      fn node ->
        case :cerl.type(node) do
          :case -> if should_log?(:cerl.case_arg(node)), do: :cerl.abstract(:ok), else: node
          :let -> if should_log?(:cerl.let_arg(node)), do: :cerl.abstract(:ok), else: node
          _ -> node
        end
      end,
      def
    )
  end

  defp should_log?(node) do
    :cerl.type(node) == :call and :cerl.is_literal(:cerl.call_module(node)) and
      :cerl.is_literal(:cerl.call_name(node)) and
      {:cerl.concrete(:cerl.call_module(node)), :cerl.concrete(:cerl.call_name(node))} ==
        {Logger, :__should_log__}
  end

  # ------------------------------------------------------------------
  # Entry points

  defp entries(mod, def) do
    kinds = def.behaviours |> Enum.map(&{&1, @kinds[&1]}) |> Enum.filter(&elem(&1, 1))

    callbacks =
      for {behaviour, kind} <- kinds,
          {name, arity} <- callbacks(behaviour, kind, def),
          fun = def.funs[{name, arity}],
          fun != nil,
          not injected?(fun, def.source),
          uniq: true,
          do: %{module: mod, kind: kind, entry: {name, arity}, notes: notes(kind, def)}

    covered = reach_local(Enum.map(callbacks, &{mod, elem(&1.entry, 0), elem(&1.entry, 1)}))

    raw =
      for {{name, arity}, _} <- def.funs,
          mfa = {mod, name, arity},
          info(mfa).receive,
          not MapSet.member?(covered, mfa),
          do: %{module: mod, kind: :raw, entry: {name, arity}, notes: []}

    callbacks ++ raw
  end

  defp callbacks(_behaviour, :gen_statem, def) do
    base = [init: 1, terminate: 3]

    case callback_mode(def) do
      {:ok, modes} ->
        if :state_functions in modes do
          # every exported function of arity 3 can be a state
          states =
            for {name, 3} <- def.exports,
                name not in [:terminate, :code_change, :format_status, :handle_event],
                do: {name, 3}

          base ++ states
        else
          base ++ [handle_event: 4]
        end

      :unknown ->
        base ++ [handle_event: 4]
    end
  end

  defp callbacks(behaviour, kind, _def) do
    case @known[kind] do
      nil -> behaviour_callbacks(behaviour)
      list -> list
    end
  end

  # What callback_mode/0 returns, if it is a constant.
  defp callback_mode(def) do
    with fun when fun != nil <- def.funs[{:callback_mode, 0}],
         body = :cerl.fun_body(fun),
         true <- :cerl.is_literal(body),
         modes = List.wrap(:cerl.concrete(body)),
         true <- Enum.all?(modes, &is_atom/1) do
      {:ok, modes}
    else
      _ -> :unknown
    end
  end

  # Things about the module that decide whether its entry points are the
  # whole story.
  defp notes(:gen_statem, def) do
    case callback_mode(def) do
      {:ok, modes} -> if :state_enter in modes, do: [:state_enter], else: []
      :unknown -> [:unknown_dispatch]
    end
  end

  defp notes(_kind, _def), do: []

  # The literal list returned by behaviour_info(:callbacks).
  defp behaviour_callbacks(behaviour) do
    key = {:census_callbacks, behaviour}

    case Process.get(key) do
      nil ->
        defs = Process.get(:census).defs

        fun =
          case defs[behaviour] do
            %{funs: funs} ->
              funs[{:behaviour_info, 1}]

            nil ->
              dirs = List.wrap(:persistent_term.get({__MODULE__, :index}, %{})[behaviour])

              with {:ok, core} <- Loader.core(behaviour, dirs) do
                Enum.find_value(:cerl.module_defs(core), fn {n, d} ->
                  if {:cerl.fname_id(n), :cerl.fname_arity(n)} == {:behaviour_info, 1}, do: d
                end)
              else
                _ -> nil
              end
          end

        list =
          if fun do
            :cerl_trees.fold(
              fn node, acc ->
                with true <- :cerl.is_literal(node),
                     [_ | _] = l <- :cerl.concrete(node),
                     true <-
                       Enum.all?(l, &match?({n, a} when is_atom(n) and is_integer(a), &1)) do
                  l ++ acc
                else
                  _ -> acc
                end
              end,
              [],
              fun
            )
            |> Enum.uniq()
            |> Enum.reject(fn {n, _} ->
              n in [:code_change, :format_status, :child_spec, :render, :__live__]
            end)
          else
            []
          end

        Process.put(key, list)
        list

      list ->
        list
    end
  end

  # Defined by a `use` macro of a library (location: :keep), not written here.
  defp injected?(fun, source) do
    Enum.any?(:cerl.get_ann(fun), fn
      {:file, f} -> source != "" and Path.basename(to_string(f)) != Path.basename(source)
      _ -> false
    end)
  end

  # ------------------------------------------------------------------
  # Per-function facts, computed once

  defp info({mod, name, arity} = mfa) do
    state = Process.get(:census)

    case state.info do
      %{^mfa => info} ->
        info

      _ ->
        info =
          case state.defs[mod][:funs][{name, arity}] do
            nil -> nil
            def -> scan(mod, name, arity, :cerl.fun_body(def), state.app)
          end

        info =
          info ||
            %{
              sites: missing(name, arity, mod),
              calls: [],
              nontail: [],
              effect: false,
              receive: false,
              closures: [],
              tries: [],
              uses: []
            }

        state = Process.get(:census)
        Process.put(:census, %{state | info: Map.put(state.info, mfa, info)})
        info
    end
  end

  defp missing(name, arity, mod) do
    if String.contains?(Atom.to_string(name), "$^"),
      do: [],
      else: [{:language, "no Core Erlang", "#{inspect(mod)}.#{name}/#{arity}"}]
  end

  defp scan(mod, name, arity, body, app) do
    where = "#{inspect(mod)}.#{name}/#{arity}"
    {sites, calls, effect, recv, uses} = facts(body, mod, app, where)

    # Closures: those handed to a loop call are compiled in place.
    {loop_funs, loop_vars} =
      :cerl_trees.fold(
        fn node, {funs, vars} = acc ->
          with :call <- :cerl.type(node),
               m = :cerl.call_module(node),
               f = :cerl.call_name(node),
               true <- :cerl.is_literal(m) and :cerl.is_literal(f),
               args = :cerl.call_args(node),
               true <- Compiler.loop_call?({:cerl.concrete(m), :cerl.concrete(f), length(args)}) do
            Enum.reduce(args, acc, fn a, {funs, vars} ->
              case :cerl.type(a) do
                :fun -> {[a | funs], vars}
                :var -> {funs, [:cerl.var_name(a) | vars]}
                _ -> {funs, vars}
              end
            end)
          else
            _ -> {funs, vars}
          end
        end,
        {[], []},
        body
      )

    bound =
      :cerl_trees.fold(
        fn node, acc ->
          with :let <- :cerl.type(node),
               [v] <- :cerl.let_vars(node),
               arg = :cerl.let_arg(node),
               :fun <- :cerl.type(arg),
               true <- :cerl.var_name(v) in loop_vars do
            [arg | acc]
          else
            _ -> acc
          end
        end,
        [],
        body
      )

    # the functions of a letrec (a receive, an Erlang comprehension) are
    # part of the enclosing function, not closures
    letrec =
      :cerl_trees.fold(
        fn node, acc ->
          if :cerl.type(node) == :letrec,
            do: Enum.map(:cerl.letrec_defs(node), &elem(&1, 1)) ++ acc,
            else: acc
        end,
        [],
        body
      )

    in_loop = loop_funs ++ bound ++ letrec

    # Closures handed to library code the compiler translates itself (Enum,
    # :lists, Map, ... other than the loops it compiles in place): there
    # they are called from code without effects. One that is called by the
    # application's own code, or by a stub, runs as process code.
    {out_funs, out_vars} =
      :cerl_trees.fold(
        fn node, {funs, vars} = acc ->
          with :call <- :cerl.type(node),
               m = :cerl.call_module(node),
               f = :cerl.call_name(node),
               args = :cerl.call_args(node),
               false <-
                 :cerl.is_literal(m) and :cerl.is_literal(f) and
                   Compiler.loop_call?({:cerl.concrete(m), :cerl.concrete(f), length(args)}),
               false <- match?({:call, _}, Survey.classify(node, mod, {app, app})),
               # (library functions that take a closure with effects: the
               # compiler runs them from their own source)
               false <-
                 :cerl.is_literal(m) and :cerl.is_literal(f) and
                   Compiler.effect_closure_ok?(
                     {:cerl.concrete(m), :cerl.concrete(f), length(args)}
                   ),
               # A function the scenario has to stub (telemetry, a repo, a
               # library the compiler does not translate) is written in
               # Elixir for the model: the closure it calls runs as process
               # code. What is left is the compiler's own library code.
               true <-
                 :cerl.is_literal(m) and :cerl.is_literal(f) and
                   Compiler.supported_call?(:cerl.concrete(m), :cerl.concrete(f), length(args)) do
            to = {:cerl.concrete(m), :cerl.concrete(f), length(args)}

            Enum.reduce(args, acc, fn a, {funs, vars} ->
              case :cerl.type(a) do
                :fun -> {[{a, to} | funs], vars}
                :var -> {funs, [{:cerl.var_name(a), to} | vars]}
                _ -> {funs, vars}
              end
            end)
          else
            _ -> {funs, vars}
          end
        end,
        {[], []},
        body
      )

    out_bound =
      :cerl_trees.fold(
        fn node, acc ->
          with :let <- :cerl.type(node),
               [v] <- :cerl.let_vars(node),
               arg = :cerl.let_arg(node),
               :fun <- :cerl.type(arg),
               {_, to} <- List.keyfind(out_vars, :cerl.var_name(v), 0) do
            [{arg, to} | acc]
          else
            _ -> acc
          end
        end,
        [],
        body
      )

    handed = out_funs ++ out_bound

    closures =
      :cerl_trees.fold(
        fn node, acc ->
          with true <- :cerl.type(node) == :fun and node not in in_loop,
               {_, to} <- List.keyfind(handed, node, 0) do
            {_, c, e, r, _} = facts(:cerl.fun_body(node), mod, app, where)
            [%{calls: c, effect: e, receive: r, to: to} | acc]
          else
            _ -> acc
          end
        end,
        [],
        body
      )

    # the protected part of every try: it must be free of effects
    tries =
      :cerl_trees.fold(
        fn node, acc ->
          if :cerl.type(node) == :try do
            {_, c, e, _, _} = facts(:cerl.try_arg(node), mod, app, where)
            [%{calls: c, effect: e} | acc]
          else
            acc
          end
        end,
        [],
        body
      )

    # callees that are called somewhere other than as the last thing the
    # function does (a loop with effects is translated only if it calls
    # itself last)
    callee = fn node ->
      case :cerl.type(node) in [:call, :apply] and Survey.classify(node, mod, {app, app}) do
        {:call, c} -> [c]
        _ -> []
      end
    end

    everywhere =
      :cerl_trees.fold(fn node, acc -> callee.(node) ++ acc end, [], body) |> Enum.frequencies()

    last = body |> last_calls() |> Enum.flat_map(callee) |> Enum.frequencies()

    %{
      sites: sites,
      calls: Enum.uniq(calls),
      nontail: for({c, n} <- everywhere, n > Map.get(last, c, 0), do: c),
      effect: effect,
      receive: recv,
      closures: closures,
      tries: tries,
      uses: uses
    }
  end

  # The calls whose result is the result of the expression.
  defp last_calls(node) do
    case :cerl.type(node) do
      t when t in [:call, :apply] ->
        [node]

      :let ->
        last_calls(:cerl.let_body(node))

      :seq ->
        last_calls(:cerl.seq_body(node))

      :case ->
        Enum.flat_map(:cerl.case_clauses(node), &last_calls(:cerl.clause_body(&1)))

      :letrec ->
        last_calls(:cerl.letrec_body(node)) ++
          Enum.flat_map(:cerl.letrec_defs(node), fn {_, f} -> last_calls(:cerl.fun_body(f)) end)

      :receive ->
        Enum.flat_map(:cerl.receive_clauses(node), &last_calls(:cerl.clause_body(&1))) ++
          last_calls(:cerl.receive_action(node))

      _ ->
        []
    end
  end

  # {unsupported sites, in-application calls, has an effect, has a receive, uses}
  defp facts(body, mod, app, _where) do
    # binaries that are patterns (matching) as opposed to constructions
    patterns =
      :cerl_trees.fold(
        fn node, acc ->
          if :cerl.type(node) == :clause do
            Enum.reduce(:cerl.clause_pats(node), acc, fn pat, acc ->
              :cerl_trees.fold(
                fn n, acc -> if :cerl.type(n) == :binary, do: MapSet.put(acc, n), else: acc end,
                acc,
                pat
              )
            end)
          else
            acc
          end
        end,
        MapSet.new(),
        body
      )

    :cerl_trees.fold(
      fn node, {sites, calls, effect, recv, uses} ->
        {effect, recv, uses} = effect(node, effect, recv, uses)

        case Survey.classify(node, mod, {app, app}) do
          :ok ->
            {through_variable(node) ++ sites, calls, effect, recv, uses}

          {:call, callee} ->
            {sites, [callee | calls], effect, recv, uses}

          {:issue, {tier, cat}} ->
            detail =
              cond do
                :cerl.type(node) != :binary -> Survey.detail(node)
                MapSet.member?(patterns, node) -> "binary pattern"
                true -> "binary construction"
              end

            {[{tier, cat, detail} | sites], calls, effect, recv, uses}
        end
      end,
      {[], [], false, false, []},
      body
    )
  end

  # mod.fun(...) with the module in a variable: the compiler resolves it
  # among the modules of the scenario, which therefore has to name them.
  defp through_variable(node) do
    with :call <- :cerl.type(node),
         false <- :cerl.is_literal(:cerl.call_module(node)),
         name = :cerl.call_name(node),
         true <- :cerl.is_literal(name) do
      [
        {:stub, "a callback module the scenario has to supply",
         "module.#{:cerl.concrete(name)}/#{length(:cerl.call_args(node))}"}
      ]
    else
      _ -> []
    end
  end

  @spawn ~w(spawn spawn_link spawn_monitor spawn_opt spawn_request)a
  @interaction [
    GenServer,
    :gen_server,
    :gen_statem,
    :gen_event,
    :gen,
    Supervisor,
    DynamicSupervisor,
    :supervisor,
    Task,
    Task.Supervisor,
    Agent,
    :proc_lib,
    Registry,
    :pg,
    :global,
    Phoenix.PubSub,
    GenStage
  ]

  defp effect(node, effect, recv, uses) do
    case :cerl.type(node) do
      :primop ->
        if :cerl.concrete(:cerl.primop_name(node)) == :recv_peek_message,
          do: {true, true, uses},
          else: {effect, recv, uses}

      :call ->
        m = :cerl.call_module(node)
        f = :cerl.call_name(node)

        if :cerl.is_literal(m) and :cerl.is_literal(f) do
          mfa = {m, f, _} = {:cerl.concrete(m), :cerl.concrete(f), length(:cerl.call_args(node))}

          uses =
            cond do
              m == Agent -> [:agent | uses]
              m in [Task, Task.Supervisor] -> [:task | uses]
              m in [:erlang, Kernel, :proc_lib] and f in @spawn -> [:spawn | uses]
              m == :proc_lib and f in [:start_link, :start, :init_ack] -> [:spawn | uses]
              m in [Registry, :pg, :global, :gproc] -> [:registry | uses]
              m == :ets -> [:ets | uses]
              m == :persistent_term -> [:persistent_term | uses]
              m in [Phoenix.PubSub] -> [:pubsub | uses]
              true -> uses
            end

          e =
            Compiler.effect_call?(mfa) or m in @interaction or
              (m in [:erlang, Process] and f in @spawn)

          {effect or e, recv, uses}
        else
          {effect, recv, uses}
        end

      _ ->
        {effect, recv, uses}
    end
  end

  # ------------------------------------------------------------------
  # Reachability and structural issues

  defp reach_local(entries) do
    walk(entries, MapSet.new(), fn {m, _, _}, {cm, _, _} -> m == cm end)
  end

  defp walk([], seen, _follow), do: seen

  defp walk([mfa | rest], seen, follow) do
    if MapSet.member?(seen, mfa) do
      walk(rest, seen, follow)
    else
      next = Enum.filter(info(mfa).calls, &follow.(mfa, &1))
      walk(next ++ rest, MapSet.put(seen, mfa), follow)
    end
  end

  defp analyse(%{module: mod, entry: {name, arity}} = row) do
    entry = {mod, name, arity}

    local = walk([entry], MapSet.new(), fn {m, _, _}, {cm, _, _} -> m == cm end)
    deep = walk([entry], MapSet.new(), fn _, _ -> true end)

    stubs =
      for mfa <- local,
          {cm, _, _} <- info(mfa).calls,
          cm != mod,
          uniq: true,
          do: {:stub, "another module of the same application", inspect(cm)}

    # (state enter calls are modelled since step 33)
    enter = []

    Map.merge(row, %{
      local: Enum.uniq(issues(local, :local) ++ stubs ++ enter),
      deep: Enum.uniq(issues(deep, :deep) ++ enter),
      size: MapSet.size(deep)
    })
  end

  defp issues(set, depth) do
    follow = fn {m, _, _} = mfa ->
      Enum.filter(info(mfa).calls, fn {cm, _, _} = c ->
        MapSet.member?(set, c) and (depth == :deep or cm == m)
      end)
    end

    # effectful: has an effect itself or calls a function that has; a
    # function of another module counts with everything it reaches
    effectful =
      fixpoint(set, follow, fn mfa ->
        info(mfa).effect or
          (depth == :local and
             Enum.any?(info(mfa).calls, fn c -> not MapSet.member?(set, c) and effect_deep(c) end))
      end)

    closures =
      for mfa <- set,
          c <- info(mfa).closures,
          c.effect or
            Enum.any?(c.calls, fn x ->
              MapSet.member?(effectful, x) or
                (depth == :local and not MapSet.member?(set, x) and effect_deep(x))
            end),
          uniq: true do
        {:language, "effects in a closure handed to a library function",
         if(c.receive, do: "receive", else: "send / call / runtime") <>
           " in a closure for " <>
           Exception.format_mfa(elem(c.to, 0), elem(c.to, 1), elem(c.to, 2))}
      end

    Enum.flat_map(set, &info(&1).sites) ++ closures
  end

  defp effect_deep(mfa) do
    case Process.get({:census_effect, mfa}) do
      nil ->
        reach = walk([mfa], MapSet.new(), fn _, _ -> true end)
        result = Enum.any?(reach, &info(&1).effect)
        Process.put({:census_effect, mfa}, result)
        result

      result ->
        result
    end
  end

  defp fixpoint(set, follow, base) do
    start = set |> Enum.filter(base) |> MapSet.new()

    Stream.iterate(start, fn acc ->
      Enum.reduce(set, acc, fn mfa, acc ->
        if not MapSet.member?(acc, mfa) and Enum.any?(follow.(mfa), &MapSet.member?(acc, &1)),
          do: MapSet.put(acc, mfa),
          else: acc
      end)
    end)
    |> Stream.chunk_every(2, 1)
    |> Enum.find_value(fn [a, b] -> if MapSet.size(a) == MapSet.size(b), do: a end)
  end

  # ------------------------------------------------------------------
  # Features: the unit of work an issue asks for

  @doc "Maps an issue `{tier, category, detail}` to the feature that would remove it."
  def feature({:stub, cat, _}), do: {:stub, cat}

  def feature({:language, "binaries and strings", detail}) do
    cond do
      detail == "binary pattern" ->
        {:language, "binary pattern matching (<<a, rest::binary>>)"}

      detail == "binary construction" or String.starts_with?(detail, "literal") ->
        {:language, "binary construction (<<>>, string interpolation)"}

      detail in ["String.Chars.to_string/1"] ->
        {:language, "binary construction (<<>>, string interpolation)"}

      String.starts_with?(detail, ":erlang.") ->
        {:language, "binary BIFs (byte_size, binary_part, term_to_binary, atom/list conversions)"}

      true ->
        {:language, "String / :binary / inspect / to_string library calls"}
    end
  end

  def feature({:language, "try / rescue" <> _, detail}) do
    if detail == "catch",
      do: {:language, "catch Expr (the old form)"},
      else: {:language, "raise (an exception of the application, or with options)"}
  end

  def feature({:runtime, "other OTP calls" <> _, detail}) do
    mod = detail |> String.split(".") |> Enum.drop(-1) |> Enum.join(".")

    cond do
      mod in ["GenServer", ":gen_server", ":gen_statem", ":gen", ":gen_event"] ->
        {:runtime,
         "GenServer / gen_statem API beyond call, cast, reply (start, stop, whereis, multi_call)"}

      mod in ["Supervisor", "DynamicSupervisor", ":supervisor"] ->
        {:runtime,
         "Supervisor / DynamicSupervisor API (start_child, terminate_child, which_children)"}

      mod in ["Task", "Task.Supervisor"] ->
        {:runtime, "Task (async, await, start, Task.Supervisor)"}

      mod == "Agent" ->
        {:runtime, "Agent"}

      true ->
        {:runtime, ":proc_lib / :sys"}
    end
  end

  def feature({:runtime, "monitors, links" <> _, detail}) do
    fun = detail |> String.split(".") |> List.last() |> String.split("/") |> hd()

    cond do
      String.starts_with?(fun, "spawn") ->
        {:runtime, "spawn (spawn, spawn_link, spawn_monitor, spawn_opt)"}

      fun in ~w(node nodes monitor_node) ->
        {:runtime, "node(), nodes(), monitor_node"}

      fun in ~w(whereis register unregister registered) ->
        {:runtime, "name registration (whereis, register, unregister)"}

      fun in ~w(alias unalias) ->
        {:runtime, "process aliases"}

      true ->
        {:runtime,
         "process info and housekeeping (process_info, hibernate, garbage_collect, group_leader)"}
    end
  end

  def feature({:pure, "Kernel / Integer / Atom helpers", "Kernel.inspect/" <> _}),
    do: {:language, "binary construction (<<>>, string interpolation)"}

  def feature({:pure, "more pure :erlang BIFs" <> _, ":erlang." <> rest}) do
    if String.starts_with?(rest, [
         "open_port",
         "port_",
         "list_to_port",
         "trace",
         "system_",
         "halt"
       ]),
       do: {:stub, "ports, tracing, system"},
       else: {:pure, "more pure :erlang BIFs (setelement, rem, is_record, list_to_tuple, ceil)"}
  end

  def feature({:pure, "Enum / List / :lists", detail}),
    do: {:pure, pure_module(detail, "Enum / Stream / :lists functions not yet translated")}

  def feature({:pure, cat, _}), do: {:pure, cat}
  def feature({tier, cat, _}), do: {tier, cat}

  defp pure_module(_detail, default), do: default

  @doc """
  Records where every module of the surveyed applications lives, so a
  behaviour defined in one application is found when another implements it.
  """
  def index(apps) do
    index =
      for {_app, dir} <- apps, beam <- Path.wildcard(Path.join(dir, "*.beam")), into: %{} do
        {beam |> Path.basename(".beam") |> String.to_atom(), dir}
      end

    :persistent_term.put({__MODULE__, :index}, index)
  end

  # ------------------------------------------------------------------
  # Reporting

  @doc """
  Text report over collected applications. Options: `depth` (`:local` or
  `:deep`), `apps` (restrict to these application names), `detail` (how
  many exact calls to list per feature).

  Supervisors are counted but left out of the percentages: they need a
  model of supervision, not translation of their `init/1`.
  """
  def report(results, opts \\ []) do
    depth = Keyword.get(opts, :depth, :local)
    only = Keyword.get(opts, :apps)
    detail = Keyword.get(opts, :detail, 0)

    all =
      for r <- results, only == nil or r.app in only, row <- r.rows, do: Map.put(row, :app, r.app)

    supervisors = Enum.count(all, &(&1.kind == :supervisor))

    rows =
      for row <- all, row.kind != :supervisor do
        issues = Map.fetch!(row, depth)

        feats =
          issues |> Enum.map(&feature/1) |> Enum.reject(&(elem(&1, 0) == :stub)) |> Enum.uniq()

        Map.merge(row, %{issues: issues, feats: feats})
      end

    n = length(rows)
    pc = fn k -> "#{pad(k, 5)} #{pad(round(100 * k / max(n, 1)), 3)}%" end

    freq =
      rows |> Enum.flat_map(& &1.feats) |> Enum.frequencies() |> Enum.sort_by(&(-elem(&1, 1)))

    every = MapSet.new(Enum.map(freq, &elem(&1, 0)))
    ok = fn set -> Enum.count(rows, fn r -> Enum.all?(r.feats, &MapSet.member?(set, &1)) end) end
    kept = smallest(every, ok, ceil(0.8 * n))

    {_, _, order} =
      Enum.reduce(1..MapSet.size(kept)//1, {MapSet.new(), kept, []}, fn _, {have, left, lines} ->
        {k, f} =
          left
          |> Enum.map(fn f -> {ok.(MapSet.put(have, f)), f} end)
          |> Enum.max_by(fn {k, f} ->
            {k, Enum.find_value(freq, fn {g, c} -> g == f && c end)}
          end)

        {MapSet.put(have, f), MapSet.delete(left, f),
         lines ++ ["#{pc.(k)}  + [#{elem(f, 0)}] #{elem(f, 1)}"]}
      end)

    kinds =
      for {kind, l} <-
            rows |> Enum.group_by(& &1.kind) |> Enum.sort_by(fn {_, l} -> -length(l) end) do
        "  #{String.pad_trailing(to_string(kind), 14)} #{pad(l |> Enum.map(& &1.module) |> Enum.uniq() |> length(), 4)} modules #{pad(length(l), 5)} entry points #{pad(Enum.count(l, &(&1.feats == [])), 5)} with stubs #{pad(Enum.count(l, fn r -> Enum.all?(r.feats, &MapSet.member?(kept, &1)) end), 5)} with the 80% set"
      end

    details =
      if detail > 0 do
        ["", "Exact calls per feature (entry points)"] ++
          for {feat, _} <- freq do
            top =
              for(
                r <- rows,
                i <- Enum.uniq_by(r.issues, &elem(&1, 2)),
                feature(i) == feat,
                do: elem(i, 2)
              )
              |> Enum.frequencies()
              |> Enum.sort_by(&(-elem(&1, 1)))
              |> Enum.take(detail)

            "  [#{elem(feat, 0)}] #{elem(feat, 1)}\n      " <>
              Enum.map_join(top, ", ", fn {x, c} -> "#{x} (#{c})" end)
          end
      else
        []
      end

    # Whole modules: every entry point of the module is covered.
    mods = Enum.group_by(rows, &{&1.app, &1.module})
    nm = map_size(mods)
    whole = fn pred -> Enum.count(mods, fn {_, l} -> Enum.all?(l, pred) end) end
    with_set = fn r -> Enum.all?(r.feats, &MapSet.member?(kept, &1)) end
    pm = fn k -> "#{pad(k, 5)} #{pad(round(100 * k / max(nm, 1)), 3)}%" end

    # Per application, so that a large one does not decide the result.
    apps =
      for {app, l} <- rows |> Enum.group_by(& &1.app) |> Enum.sort_by(fn {_, l} -> -length(l) end) do
        ms = Enum.group_by(l, & &1.module)
        full = Enum.count(ms, fn {_, x} -> Enum.all?(x, with_set) end)

        %{
          app: app,
          entries: length(l),
          stubbed: Enum.count(l, &(&1.feats == [])),
          set: Enum.count(l, with_set),
          modules: map_size(ms),
          whole: full
        }
      end

    mean = fn f -> round(100 * Enum.sum(Enum.map(apps, f)) / max(length(apps), 1)) end

    app_lines =
      for a <- apps do
        "  #{String.pad_trailing(a.app, 24)} #{pad(a.entries, 4)} entry points #{pad(a.stubbed, 4)} with stubs #{pad(a.set, 4)} with the set   #{pad(a.whole, 3)} of #{pad(a.modules, 3)} modules whole"
      end

    unknown = Enum.count(rows, &(:unknown_dispatch in &1.notes))

    unreadable =
      for(r <- results, only == nil or r.app in only, do: Map.get(r, :unreadable, 0))
      |> Enum.sum()

    Enum.join(
      [
        "#{n} entry points in #{nm} modules (depth: #{depth}); #{supervisors} supervisors not counted",
        "not known: #{unreadable} modules without debug information, #{unknown} entry points of state machines whose dispatch could not be read",
        "",
        "Entry points",
        "#{pc.(Enum.count(rows, &(&1.issues == [])))}  translate as they are",
        "#{pc.(Enum.count(rows, &(&1.feats == [])))}  with the environment stubbed",
        "#{pc.(Enum.count(rows, with_set))}  with the feature set below",
        "",
        "Whole modules (every entry point of the module)",
        "#{pm.(whole.(&(&1.issues == [])))}  translate as they are",
        "#{pm.(whole.(&(&1.feats == [])))}  with the environment stubbed",
        "#{pm.(whole.(with_set))}  with the feature set below",
        "",
        "Mean over the #{length(apps)} applications: #{mean.(&(&1.stubbed / &1.entries))}% of entry points with stubs, #{mean.(&(&1.set / &1.entries))}% with the set, #{mean.(&(&1.whole / &1.modules))}% of modules whole with the set",
        "",
        "By kind of process"
      ] ++
        kinds ++
        ["", "By application"] ++
        app_lines ++
        ["", "Missing features, by entry points they block"] ++
        Enum.map(freq, fn {{t, f}, k} -> "#{pc.(k)}  [#{t}] #{f}" end) ++
        [
          "",
          "Smallest set found that reaches 80% of entry points (#{MapSet.size(kept)} of #{MapSet.size(every)} groups), cumulative.",
          "A group is credited as a whole once chosen and effort is not priced: read it as a backlog, not a forecast."
        ] ++
        order ++ details,
      "\n"
    )
  end

  # Drops, one at a time, the feature whose absence costs the fewest entry
  # points, for as long as the target is still met.
  defp smallest(set, ok, target) do
    candidates =
      set
      |> Enum.map(fn f -> {ok.(MapSet.delete(set, f)), f} end)
      |> Enum.filter(&(elem(&1, 0) >= target))

    case Enum.max(candidates, fn -> nil end) do
      nil -> set
      {_, f} -> smallest(MapSet.delete(set, f), ok, target)
    end
  end

  defp pad(v, n), do: String.pad_leading(to_string(v), n)

  @doc "One line per application: name, version, modules, entry points."
  def manifest(results) do
    for r <- Enum.sort_by(results, & &1.app) do
      "#{r.app} #{r.version}: #{r.modules} modules, #{length(r.rows)} entry points"
    end
  end

  @doc "Collects several applications, `[{name, ebin}]`, in parallel."
  def collect_all(apps, opts \\ []) do
    index(apps)

    apps
    |> Task.async_stream(fn {app, dir} -> collect(app, dir, opts) end,
      timeout: :infinity,
      max_concurrency: System.schedulers_online()
    )
    |> Enum.map(fn {:ok, r} -> r end)
  end
end
