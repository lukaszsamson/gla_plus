defmodule GlaPlus.Compiler do
  @moduledoc """
  Core Erlang to TLA+ definitions.

  Code is compiled in continuation-passing style at compile time. Pure code
  becomes one TLA+ expression. Every effect ends the expression with an
  *outcome* (see `GlaTerm.tla`) that names the segment to continue in and
  carries that segment's live variables, so an action performs at most one
  enqueue.

  Three kinds of definitions are produced:

    * `S<n>(self, e, r)`  a segment: resumes with environment record `e` and
      the value `r` the effect produced;
    * `J<n>(self, ..., r)` a join point, so the code after a multi-clause
      `case` is emitted once;
    * `E<n>(self, ...)`   a callback entry.

  Anything the compiler cannot translate becomes `OUnsup(id, loc)`. Whether
  that is reached is decided by the model checker, not here.
  """

  alias GlaPlus.Loader

  @bifs %{
    {:+, 2} => "BifAdd",
    {:-, 2} => "BifSub",
    {:*, 2} => "BifMul",
    {:div, 2} => "BifDiv",
    {:-, 1} => "BifNeg",
    {:"=:=", 2} => "BifEq",
    {:==, 2} => "BifEq",
    {:"=/=", 2} => "BifNe",
    {:"/=", 2} => "BifNe",
    {:<, 2} => "BifLt",
    {:>, 2} => "BifGt",
    {:"=<", 2} => "BifLe",
    {:>=, 2} => "BifGe",
    {:not, 1} => "BifNot",
    {:and, 2} => "BifAnd",
    {:or, 2} => "BifOr",
    {:is_integer, 1} => "BifIsInteger",
    {:is_atom, 1} => "BifIsAtom",
    {:is_boolean, 1} => "BifIsBoolean",
    {:is_tuple, 1} => "BifIsTuple",
    {:is_list, 1} => "BifIsList",
    {:is_map, 1} => "BifIsMap",
    {:is_pid, 1} => "BifIsPid",
    {:element, 2} => "BifElement",
    {:tuple_size, 1} => "BifTupleSize",
    {:hd, 1} => "BifHd",
    {:tl, 1} => "BifTl",
    {:length, 1} => "BifLength",
    {:map_get, 2} => "BifMapGet",
    {:is_map_key, 2} => "BifIsMapKey",
    {:map_size, 1} => "BifMapSize"
  }

  @maps_bifs %{
    {:get, 2} => "BifMapGet",
    {:put, 3} => "BifMapPut",
    {:update, 3} => "BifMapUpdate",
    {:is_key, 2} => "BifIsMapKey",
    {:size, 1} => "BifMapSize"
  }

  defstruct defs: [], segments: [], diagnostics: [], assumptions: [], deferred_reply: false

  @doc "Whether a remote call is translated by the compiler itself."
  def supported_call?(mod, fun, arity) do
    (mod == :erlang and is_map_key(@bifs, {fun, arity})) or
      (mod == :maps and is_map_key(@maps_bifs, {fun, arity})) or
      {mod, fun, arity} in [{:erlang, :self, 0}, {:erlang, :send, 2}, {:erlang, :!, 2}] or
      (mod == :erlang and fun in [:error, :exit, :throw] and arity == 1) or
      (mod in [GenServer, :gen_server] and
         {fun, arity} in [{:call, 2}, {:call, 3}, {:cast, 2}, {:reply, 2}])
  end

  # ---------------------------------------------------------------------
  # Public API. All calls must happen inside `session/2`.

  @doc """
  Runs `fun` with a fresh compilation state. `modules` are the modules whose
  functions may be inlined. Returns `{fun_result, %Compiler{}}`.
  """
  def session(modules, fun) do
    Process.put(:gla_state, %{n: 0, defs: [], segments: [], diags: [], assumptions: MapSet.new()})
    Process.put(:gla_mods, MapSet.new(modules))
    Process.put(:gla_loc, "")
    Process.put(:gla_cores, %{})
    Process.put(:gla_entries, %{})

    try do
      result = fun.()
      st = Process.get(:gla_state)

      {result,
       %__MODULE__{
         defs: Enum.reverse(st.defs),
         segments: Enum.reverse(st.segments),
         diagnostics: Enum.reverse(st.diags),
         assumptions: Enum.sort(st.assumptions),
         deferred_reply: Process.get(:gla_deferred_reply, false)
       }}
    after
      for key <- [:gla_state, :gla_mods, :gla_loc, :gla_cores, :gla_entries, :gla_deferred_reply],
          do: Process.delete(key)
    end
  end

  @doc """
  Compiles `mod.fun(args...)` as a process entry. Returns
  `{segment_name, env_code}` for the initial frame. `args` are TLA+ codes.
  """
  def entry_segment(mod, fun, args) do
    key = {mod, fun, length(args)}

    # Clients running the same function share one compiled entry.
    {name, params} =
      case Process.get(:gla_entries) do
        %{^key => entry} ->
          entry

        entries ->
          entry = compile_entry_segment(mod, fun, length(args))
          Process.put(:gla_entries, Map.put(Process.get(:gla_entries, entries), key, entry))
          entry
      end

    env_code =
      if params == [],
        do: "<<>>",
        else:
          "[" <>
            Enum.map_join(Enum.zip(params, args), ", ", fn {p, a} -> "#{p} |-> #{a}" end) <> "]"

    {name, env_code}
  end

  defp compile_entry_segment(mod, fun, arity) do
    args = List.duplicate(nil, arity)
    name = fresh("S")

    case fun_def(mod, fun, length(args)) do
      {:ok, def} ->
        params = for _ <- args, do: fresh("x")
        env = bind_params(:cerl.fun_vars(def), params)
        set_loc(def, mod)
        {body, _fv} = comp(:cerl.fun_body(def), env, ctx(mod, {mod, fun, length(args)}), tail_k())
        add_segment(name, params, "r", body, "#{inspect(mod)}.#{fun}/#{length(args)}")
        {name, params}

      :error ->
        {body, _} = unsup("#{inspect(mod)}.#{fun}/#{length(args)} is not defined", ctx(mod, nil))
        add_segment(name, [], "r", body, "#{inspect(mod)}.#{fun}/#{length(args)}")
        {name, []}
    end
  end

  @doc "Compiles a callback as an operator `E<n>(self, a1, ..., an)`; returns its name."
  def entry_operator(mod, fun, arity) do
    name = fresh("E")
    params = for _ <- 1..arity//1, do: fresh("x")

    body =
      case fun_def(mod, fun, arity) do
        {:ok, def} ->
          if default_callback?(def),
            do: throw({:gla_default, {name, params, default_body(fun, params)}})

          env = bind_params(:cerl.fun_vars(def), params)
          set_loc(def, mod)
          {body, _fv} = comp(:cerl.fun_body(def), env, ctx(mod, {mod, fun, arity}), tail_k())
          body

        :error ->
          {body, _} = unsup("#{inspect(mod)}.#{fun}/#{arity} is not defined", ctx(mod, nil))
          body
      end

    add_def(
      "\\* #{inspect(mod)}.#{fun}/#{arity}\n#{name}(#{Enum.join(["self" | params], ", ")}) ==\n#{indent(body)}"
    )

    name
  catch
    {:gla_default, {name, params, body}} ->
      add_def(
        "\\* #{inspect(mod)}.#{fun}/#{arity}: default injected by `use GenServer`\n#{name}(#{Enum.join(["self" | params], ", ")}) ==\n#{indent(body)}"
      )

      name
  end

  # `use GenServer` injects defaults whose bodies (logging, Process.info)
  # are not translatable. They are recognised by their source file and
  # replaced by what they do: an unexpected call or cast stops the server,
  # an unexpected message is logged and ignored.
  defp default_callback?(def) do
    Enum.any?(:cerl.get_ann(def), fn
      {:file, f} -> String.ends_with?(to_string(f), "lib/elixir/lib/gen_server.ex")
      _ -> false
    end)
  end

  defp default_body(:handle_call, [msg, _from, _s]),
    do: "OExit(TTup(<<TAtom(\"bad_call\"), #{msg}>>), \"use GenServer default\")"

  defp default_body(:handle_cast, [msg, _s]),
    do: "OExit(TTup(<<TAtom(\"bad_cast\"), #{msg}>>), \"use GenServer default\")"

  defp default_body(:handle_info, [_msg, s]),
    do: "ORet(TTup(<<TAtom(\"noreply\"), #{s}>>), \"use GenServer default\")"

  defp default_body(_other, _params), do: "OUnsup(0, \"use GenServer default\")"

  @doc "TLA+ code of a literal Elixir term, or raises."
  def literal!(term) do
    case lit(term) do
      {:ok, code} -> code
      :error -> raise ArgumentError, "term cannot be modelled: #{inspect(term)}"
    end
  end

  # ---------------------------------------------------------------------
  # State

  defp update(fun), do: Process.put(:gla_state, fun.(Process.get(:gla_state)))

  defp fresh(prefix) do
    st = Process.get(:gla_state)
    Process.put(:gla_state, %{st | n: st.n + 1})
    "#{prefix}#{st.n + 1}"
  end

  defp add_def(text), do: update(&%{&1 | defs: [text | &1.defs]})

  defp add_segment(name, env_vars, r, body, what) do
    lets =
      if env_vars == [],
        do: "",
        else: "LET " <> Enum.map_join(env_vars, "\n    ", &"#{&1} == e.#{&1}") <> "\nIN\n"

    add_def("\\* #{what}\n#{name}(self, e, #{r}) ==\n#{indent(lets <> body)}")
    update(&%{&1 | segments: [name | &1.segments]})
  end

  defp assume(text), do: update(&%{&1 | assumptions: MapSet.put(&1.assumptions, text)})

  defp ctx(mod, mfa), do: %{mod: mod, stack: List.wrap(mfa), mode: :code}

  defp fun_def(mod, fun, arity) do
    cores = Process.get(:gla_cores)

    defs =
      case cores do
        %{^mod => defs} ->
          defs

        _ ->
          defs =
            case Loader.core(mod) do
              {:ok, core} ->
                Map.new(:cerl.module_defs(core), fn {name, def} ->
                  {{:cerl.fname_id(name), :cerl.fname_arity(name)}, def}
                end)

              :error ->
                %{}
            end

          Process.put(:gla_cores, Map.put(cores, mod, defs))
          defs
      end

    Map.fetch(defs, {fun, arity})
  end

  # Source location of the node being compiled, as a TLA+ string literal.
  defp set_loc(node, mod \\ nil) do
    ann = :cerl.get_ann(node)

    line =
      Enum.find_value(ann, fn
        {l, _c} when is_integer(l) -> l
        l when is_integer(l) -> l
        _ -> nil
      end)

    file =
      Enum.find_value(ann, fn
        {:file, f} -> to_string(f)
        _ -> nil
      end)

    cond do
      line && file ->
        Process.put(:gla_loc, "#{Path.relative_to_cwd(file)}:#{line}")

      line ->
        Process.put(:gla_loc, String.replace(Process.get(:gla_loc), ~r/:\d+$/, "") <> ":#{line}")

      mod && Process.get(:gla_loc) == "" ->
        Process.put(:gla_loc, Loader.source(mod))

      true ->
        :ok
    end
  end

  defp loc, do: str(Process.get(:gla_loc))

  # ---------------------------------------------------------------------
  # Values and continuations
  #
  # A value or a piece of code is `{code, free_variables}`.
  # A continuation is `{:small | :big, fun}`; big ones are turned into join
  # points before being used in more than one branch.

  defp tail_k, do: {:small, fn {v, fv} -> {"ORet(#{v}, #{loc()})", fv} end}

  defp big(fun), do: {:big, fun}

  defp fvs(list),
    do: Enum.reduce(list, MapSet.new(), fn {_, fv}, acc -> MapSet.union(acc, fv) end)

  defp no_fv, do: MapSet.new()

  # A failing guard expression is false, except when what failed is the
  # model's own integer bound: GuardErr stops the check in that case.
  defp on_err(%{mode: :guard}, {reason, fv}), do: {"GuardErr(#{reason})", fv}
  defp on_err(_ctx, {reason, fv}), do: {"OExit(#{reason}, #{loc()})", fv}

  defp unsup(what, %{mode: :guard}), do: throw({:gla_unsupported, what})

  defp unsup(what, ctx) do
    st = Process.get(:gla_state)
    id = length(st.diags) + 1

    diag = %{
      id: id,
      what: what,
      loc: Process.get(:gla_loc),
      stack: for({m, f, a} <- ctx.stack, do: "#{inspect(m)}.#{f}/#{a}")
    }

    Process.put(:gla_state, %{st | diags: [diag | st.diags]})
    {"OUnsup(#{id}, #{loc()})", no_fv()}
  end

  defp reify({:small, _} = k), do: k

  defp reify({:big, fun}) do
    name = fresh("J")
    r = fresh("x")
    {body, fv} = fun.({r, MapSet.new([r])})
    params = fv |> MapSet.delete(r) |> Enum.sort()
    add_def("#{name}(#{Enum.join(["self" | params] ++ [r], ", ")}) ==\n#{indent(body)}")

    {:small,
     fn {v, vfv} ->
       {"#{name}(#{Enum.join(["self" | params] ++ [v], ", ")})",
        MapSet.union(MapSet.new(params), vfv)}
     end}
  end

  # ---------------------------------------------------------------------
  # Expressions

  defp comp(node, env, ctx, {_, kf} = k) do
    set_loc(node)

    case :cerl.type(node) do
      :literal ->
        case lit(:cerl.concrete(node)) do
          {:ok, code} -> kf.({code, no_fv()})
          :error -> unsup("literal #{inspect(:cerl.concrete(node), limit: 5)}", ctx)
        end

      :var ->
        case Map.fetch(env, :cerl.var_name(node)) do
          {:ok, v} -> kf.(v)
          :error -> unsup("reference to #{inspect(:cerl.var_name(node))}", ctx)
        end

      :tuple ->
        comp_list(:cerl.tuple_es(node), env, ctx, fn vs ->
          kf.({"TTup(<<" <> codes(vs) <> ">>)", fvs(vs)})
        end)

      :cons ->
        comp_list([:cerl.cons_hd(node), :cerl.cons_tl(node)], env, ctx, fn vs ->
          bif("BifCons", vs, ctx, k)
        end)

      :let ->
        vars = :cerl.let_vars(node)

        comp_values(:cerl.let_arg(node), env, ctx, fn vs ->
          if length(vs) == length(vars) do
            bind_all(vars, vs, env, fn env2 -> comp(:cerl.let_body(node), env2, ctx, k) end)
          else
            unsup("let with mismatched values", ctx)
          end
        end)

      :seq ->
        comp(
          :cerl.seq_arg(node),
          env,
          ctx,
          big(fn _ -> comp(:cerl.seq_body(node), env, ctx, k) end)
        )

      :case ->
        comp_case(node, env, ctx, k)

      :call ->
        comp_call(node, env, ctx, k)

      :apply ->
        op = :cerl.apply_op(node)

        with :var <- :cerl.type(op), {f, a} <- :cerl.var_name(op) do
          comp_list(:cerl.apply_args(node), env, ctx, fn vs ->
            inline(ctx.mod, f, a, vs, ctx, k)
          end)
        else
          _ -> unsup("call of a function value", ctx)
        end

      :primop ->
        comp_primop(node, env, ctx)

      :map ->
        comp_map(node, env, ctx, k)

      :try ->
        comp_try(node, env, ctx, k)

      other ->
        unsup("#{other} expression", ctx)
    end
  end

  # Elixir wraps guards in `try Expr of V -> V catch ... -> false`. In a
  # guard a failing expression already means "false", so only the
  # protected expression matters. Elsewhere `try` is not supported yet.
  defp comp_try(node, env, %{mode: :guard} = ctx, k) do
    vars = :cerl.try_vars(node)
    handler = :cerl.try_handler(node)

    if length(vars) == 1 and :cerl.is_literal(handler) and :cerl.concrete(handler) == false do
      comp(
        :cerl.try_arg(node),
        env,
        ctx,
        big(fn v ->
          bind_all(vars, [v], env, fn env2 -> comp(:cerl.try_body(node), env2, ctx, k) end)
        end)
      )
    else
      unsup("try expression", ctx)
    end
  end

  defp comp_try(_node, _env, ctx, _k), do: unsup("try expression", ctx)

  defp comp_values(node, env, ctx, fun) do
    if :cerl.type(node) == :values do
      comp_list(:cerl.values_es(node), env, ctx, fun)
    else
      comp(node, env, ctx, big(fn v -> fun.([v]) end))
    end
  end

  defp comp_list([], _env, _ctx, fun), do: fun.([])

  defp comp_list([node | rest], env, ctx, fun) do
    comp(node, env, ctx, big(fn v -> comp_list(rest, env, ctx, fn vs -> fun.([v | vs]) end) end))
  end

  defp codes(vs), do: Enum.map_join(vs, ", ", &elem(&1, 0))

  # A result-returning BIF: continue with its value, or fail with its reason.
  defp bif(op, vs, ctx, {_, kf}) do
    r = fresh("x")
    rv = {"#{r}.v", MapSet.new([r])}
    {kc, kfv} = kf.(rv)
    {ec, efv} = on_err(ctx, rv)

    {"(LET #{r} == #{op}(#{codes(vs)})\n IN  IF #{r}.ok\n     THEN #{kc}\n     ELSE #{ec})",
     kfv |> MapSet.union(efv) |> MapSet.delete(r) |> MapSet.union(fvs(vs))}
  end

  defp simple?({code, fv}),
    do: code =~ ~r/^\w+(\.v)?$/ or (MapSet.size(fv) == 0 and byte_size(code) <= 40)

  # Binds Core Erlang variables to values; LET only when the value is not
  # already a name or a short literal.
  defp bind_all([], [], env, fun), do: fun.(env)

  defp bind_all([var | vars], [v | vs], env, fun) do
    name = :cerl.var_name(var)

    if simple?(v) do
      bind_all(vars, vs, Map.put(env, name, v), fun)
    else
      x = fresh("x")
      {vc, vfv} = v
      {body, bfv} = bind_all(vars, vs, Map.put(env, name, {x, MapSet.new([x])}), fun)
      {"(LET #{x} == #{vc}\n IN  #{body})", bfv |> MapSet.delete(x) |> MapSet.union(vfv)}
    end
  end

  defp bind_params(vars, names) do
    vars
    |> Enum.zip(names)
    |> Map.new(fn {var, x} -> {:cerl.var_name(var), {x, MapSet.new([x])}} end)
  end

  # Makes every value a plain name, so patterns can refer to it repeatedly.
  defp with_names([], acc, fun), do: fun.(Enum.reverse(acc))

  defp with_names([{code, _} = v | vs], acc, fun) do
    if code =~ ~r/^\w+(\.v)?$/ do
      with_names(vs, [v | acc], fun)
    else
      x = fresh("x")
      {vc, vfv} = v
      {body, bfv} = with_names(vs, [{x, MapSet.new([x])} | acc], fun)
      {"(LET #{x} == #{vc}\n IN  #{body})", bfv |> MapSet.delete(x) |> MapSet.union(vfv)}
    end
  end

  # ---------------------------------------------------------------------
  # case and patterns

  defp comp_case(node, env, ctx, k) do
    clauses = :cerl.case_clauses(node)

    comp_values(:cerl.case_arg(node), env, ctx, fn vs ->
      with_names(vs, [], fn vs ->
        k = if length(clauses) > 1, do: reify(k), else: k
        clauses(clauses, vs, env, ctx, k)
      end)
    end)
  end

  defp clauses([], _vs, _env, ctx, _k), do: on_err(ctx, {"TAtom(\"case_clause\")", no_fv()})

  defp clauses([clause | rest], vs, env, ctx, k) do
    set_loc(clause)

    try do
      pats = :cerl.clause_pats(clause)
      if length(pats) != length(vs), do: throw({:gla_unsupported, "clause arity"})

      {conds, binds, env2} =
        pats
        |> Enum.zip(vs)
        |> Enum.reduce({[], [], env}, fn {pat, {vc, _}}, {cs, bs, e} ->
          {cs2, bs2, e2} = match(pat, vc, e)
          {cs ++ cs2, bs ++ bs2, e2}
        end)

      guard = :cerl.clause_guard(clause)

      guard_c =
        if :cerl.is_literal(guard) and :cerl.concrete(guard) == true do
          nil
        else
          comp(
            guard,
            env2,
            %{ctx | mode: :guard},
            {:small, fn {v, fv} -> {"(#{v} = True)", fv} end}
          )
        end

      {conds, binds, env2, guard_c}
    catch
      {:gla_unsupported, what} when ctx.mode == :code -> {:unsupported, what}
    else
      {conds, binds, env2, guard_c} ->
        {body, bfv} = comp(:cerl.clause_body(clause), env2, ctx, k)
        bound = MapSet.new(binds, &elem(&1, 0))
        used = if guard_c, do: MapSet.union(bfv, elem(guard_c, 1)), else: bfv
        binds = Enum.filter(binds, fn {x, _} -> MapSet.member?(used, x) end)

        lets =
          if binds == [],
            do: "",
            else:
              "LET " <>
                Enum.map_join(binds, "\n     ", fn {x, c} -> "#{x} == #{c}" end) <> "\n IN  "

        tests = conds ++ if(guard_c, do: ["(#{lets}#{elem(guard_c, 0)})"], else: [])
        gfv = if guard_c, do: elem(guard_c, 1), else: no_fv()
        own = bfv |> MapSet.union(gfv) |> MapSet.difference(bound) |> MapSet.union(fvs(vs))

        if tests == [] do
          {"(#{lets}#{body})", own}
        else
          {rc, rfv} = clauses(rest, vs, env, ctx, k)

          {"(IF #{Enum.join(tests, " /\\ ")}\n THEN (#{lets}#{body})\n ELSE #{rc})",
           MapSet.union(own, rfv)}
        end
    end
    |> case do
      {:unsupported, what} -> unsup(what, ctx)
      code -> code
    end
  end

  # Returns {conditions, bindings, env}. `v` is TLA+ code for the matched value.
  defp match(pat, v, env) do
    case :cerl.type(pat) do
      :var ->
        x = fresh("x")
        {[], [{x, v}], Map.put(env, :cerl.var_name(pat), {x, MapSet.new([x])})}

      :literal ->
        case lit(:cerl.concrete(pat)) do
          {:ok, code} -> {["(#{v} = #{code})"], [], env}
          :error -> throw({:gla_unsupported, "literal pattern"})
        end

      :tuple ->
        es = :cerl.tuple_es(pat)

        es
        |> Enum.with_index(1)
        |> Enum.reduce({["IsTup(#{v}, #{length(es)})"], [], env}, fn {p, i}, {cs, bs, e} ->
          {cs2, bs2, e2} = match(p, "Elem(#{v}, #{i})", e)
          {cs ++ cs2, bs ++ bs2, e2}
        end)

      :cons ->
        {c1, b1, e1} = match(:cerl.cons_hd(pat), "Hd(#{v})", env)
        {c2, b2, e2} = match(:cerl.cons_tl(pat), "Tl(#{v})", e1)
        {["IsCons(#{v})"] ++ c1 ++ c2, b1 ++ b2, e2}

      :alias ->
        {c1, b1, e1} = match(:cerl.alias_var(pat), v, env)
        {c2, b2, e2} = match(:cerl.alias_pat(pat), v, e1)
        {c1 ++ c2, b1 ++ b2, e2}

      :map ->
        Enum.reduce(:cerl.map_es(pat), {["IsMap(#{v})"], [], env}, fn pair, {cs, bs, e} ->
          key = :cerl.map_pair_key(pair)

          with true <- :cerl.is_literal(key), {:ok, kc} <- lit(:cerl.concrete(key)) do
            {cs2, bs2, e2} = match(:cerl.map_pair_val(pair), "MapGet(#{v}, #{kc})", e)
            {cs ++ ["HasKey(#{v}, #{kc})"] ++ cs2, bs ++ bs2, e2}
          else
            _ -> throw({:gla_unsupported, "map pattern with a non-literal key"})
          end
        end)

      other ->
        throw({:gla_unsupported, "#{other} pattern"})
    end
  end

  # ---------------------------------------------------------------------
  # Calls and effects

  defp comp_call(node, env, ctx, k) do
    m = :cerl.call_module(node)
    f = :cerl.call_name(node)
    args = :cerl.call_args(node)

    if :cerl.is_literal(m) and :cerl.is_literal(f) do
      mod = :cerl.concrete(m)
      fun = :cerl.concrete(f)
      here = Process.get(:gla_loc)

      comp_list(args, env, ctx, fn vs ->
        Process.put(:gla_loc, here)
        dispatch(mod, fun, vs, ctx, k)
      end)
    else
      unsup("call with a computed module or function name", ctx)
    end
  end

  defp dispatch(mod, fun, vs, ctx, {_, kf} = k) do
    arity = length(vs)

    cond do
      mod == :erlang and is_map_key(@bifs, {fun, arity}) ->
        bif(@bifs[{fun, arity}], vs, ctx, k)

      mod == :maps and is_map_key(@maps_bifs, {fun, arity}) ->
        bif(@maps_bifs[{fun, arity}], vs, ctx, k)

      {mod, fun, arity} == {:erlang, :self, 0} ->
        kf.({"TPid(self)", no_fv()})

      mod == :erlang and fun in [:error, :exit, :throw] and arity == 1 ->
        on_err(ctx, hd(vs))

      mod in [GenServer, :gen_server] and fun == :call and arity in [2, 3] ->
        if arity == 3,
          do: assume("GenServer.call timeouts are not modelled; every call waits forever")

        if arity == 2,
          do:
            assume(
              "GenServer.call/2's default 5 s timeout is not modelled; the call waits forever"
            )

        [to, req | _] = vs
        effect("OCall", [to, req], ctx, k, :result)

      mod in [GenServer, :gen_server] and fun == :cast and arity == 2 ->
        effect("OCast", vs, ctx, k, {"TAtom(\"ok\")", no_fv()})

      mod in [GenServer, :gen_server] and fun == :reply and arity == 2 ->
        Process.put(:gla_deferred_reply, true)

        assume(
          "GenServer.reply/2 is used, so a reply token may be held by a third process: the wait-for-cycle check is off, deadlocks are found by TLC's deadlock check only"
        )

        effect("OReply", vs, ctx, k, {"TAtom(\"ok\")", no_fv()})

      {mod, fun, arity} in [{:erlang, :send, 2}, {:erlang, :!, 2}] ->
        effect("OSend", vs, ctx, k, List.last(vs))

      MapSet.member?(Process.get(:gla_mods), mod) ->
        inline(mod, fun, arity, vs, ctx, k)

      true ->
        unsup("call to #{inspect(mod)}.#{fun}/#{arity}", ctx)
    end
  end

  # An effect ends the current action. The continuation becomes a segment;
  # `value` is what the effect evaluates to there (`:result` = resumed value).
  defp effect(_op, _vs, %{mode: :guard} = ctx, _k, _value), do: unsup("effect in a guard", ctx)

  defp effect(op, vs, _ctx, {_, kf}, value) do
    here = loc()
    here_text = Process.get(:gla_loc)
    name = fresh("S")
    r = fresh("x")

    {body, fv} =
      case value do
        :result -> kf.({r, MapSet.new([r])})
        v -> kf.(v)
      end

    env_vars = fv |> MapSet.delete(r) |> Enum.sort()
    add_segment(name, env_vars, r, body, "continues after #{op} at #{here_text}")

    env_code =
      if env_vars == [],
        do: "<<>>",
        else: "[" <> Enum.map_join(env_vars, ", ", &"#{&1} |-> #{&1}") <> "]"

    {"#{op}(#{codes(vs)}, #{str(name)}, #{env_code}, #{here})",
     MapSet.union(MapSet.new(env_vars), fvs(vs))}
  end

  defp inline(mod, fun, arity, vs, ctx, k) do
    mfa = {mod, fun, arity}

    cond do
      mfa in ctx.stack ->
        unsup("recursive call to #{inspect(mod)}.#{fun}/#{arity}", ctx)

      true ->
        case fun_def(mod, fun, arity) do
          {:ok, def} ->
            here = Process.get(:gla_loc)

            # The caller's continuation must see the caller's location again.
            k2 =
              case k do
                {kind, kf} ->
                  {kind,
                   fn v ->
                     Process.put(:gla_loc, here)
                     kf.(v)
                   end}
              end

            bind_all(:cerl.fun_vars(def), vs, %{}, fn env ->
              set_loc(def, mod)
              comp(:cerl.fun_body(def), env, %{ctx | mod: mod, stack: [mfa | ctx.stack]}, k2)
            end)

          :error ->
            unsup("call to undefined #{inspect(mod)}.#{fun}/#{arity}", ctx)
        end
    end
  end

  defp comp_primop(node, env, ctx) do
    name = :cerl.concrete(:cerl.primop_name(node))

    with :match_fail <- name,
         [arg] <- :cerl.primop_args(node),
         {:ok, reason} <- fail_reason(arg) do
      _ = env
      on_err(ctx, {str_atom(reason), no_fv()})
    else
      _ -> unsup("primop #{name}", ctx)
    end
  end

  defp fail_reason(arg) do
    case :cerl.type(arg) do
      :literal ->
        case :cerl.concrete(arg) do
          a when is_atom(a) -> {:ok, a}
          t when is_tuple(t) and is_atom(elem(t, 0)) -> {:ok, elem(t, 0)}
          _ -> :error
        end

      :tuple ->
        first = hd(:cerl.tuple_es(arg))

        if :cerl.is_literal(first) and is_atom(:cerl.concrete(first)),
          do: {:ok, :cerl.concrete(first)},
          else: :error

      _ ->
        :error
    end
  end

  defp comp_map(node, env, ctx, k) do
    comp(
      :cerl.map_arg(node),
      env,
      ctx,
      big(fn m -> map_pairs(:cerl.map_es(node), m, env, ctx, k) end)
    )
  end

  defp map_pairs([], m, _env, _ctx, {_, kf}), do: kf.(m)

  defp map_pairs([pair | rest], m, env, ctx, k) do
    op =
      if :cerl.concrete(:cerl.map_pair_op(pair)) == :exact, do: "BifMapUpdate", else: "BifMapPut"

    comp_list([:cerl.map_pair_key(pair), :cerl.map_pair_val(pair)], env, ctx, fn [key, val] ->
      bif(op, [key, val, m], ctx, big(fn m2 -> map_pairs(rest, m2, env, ctx, k) end))
    end)
  end

  # ---------------------------------------------------------------------
  # Literals and text

  defp lit(n) when is_integer(n), do: {:ok, "TInt(#{n})"}
  defp lit(a) when is_atom(a), do: {:ok, str_atom(a)}
  defp lit([]), do: {:ok, "Nil"}

  defp lit(l) when is_list(l) do
    if List.improper?(l), do: :error, else: lit_all(l, &"TList(<<#{&1}>>)")
  end

  defp lit(t) when is_tuple(t), do: lit_all(Tuple.to_list(t), &"TTup(<<#{&1}>>)")

  defp lit(m) when is_map(m) and not is_struct(m) do
    pairs =
      Enum.map(m, fn {k, v} ->
        with {:ok, kc} <- lit(k), {:ok, vc} <- lit(v), do: {:ok, "<<#{kc}, #{vc}>>"}
      end)

    if Enum.all?(pairs, &match?({:ok, _}, &1)),
      do: {:ok, "MapFromPairs(<<" <> Enum.map_join(pairs, ", ", &elem(&1, 1)) <> ">>)"},
      else: :error
  end

  defp lit(b) when is_binary(b),
    do: if(String.printable?(b), do: {:ok, "TBin(#{str(b)})"}, else: :error)

  defp lit(_), do: :error

  defp lit_all(items, wrap) do
    codes = Enum.map(items, &lit/1)

    if Enum.all?(codes, &match?({:ok, _}, &1)),
      do: {:ok, wrap.(Enum.map_join(codes, ", ", &elem(&1, 1)))},
      else: :error
  end

  defp str_atom(a), do: "TAtom(#{str(Atom.to_string(a))})"

  @doc "A TLA+ string literal."
  def str(s) do
    "\"" <>
      (s
       |> String.replace("\\", "\\\\")
       |> String.replace("\"", "\\\"")
       |> String.replace("\n", " ")) <> "\""
  end

  defp indent(text), do: text |> String.split("\n") |> Enum.map_join("\n", &("  " <> &1))
end
