defmodule GlaPlus.Survey do
  @moduledoc """
  Static coverage survey: how much of a set of real modules could the
  compiler translate today, and what stands in the way?

  For every behaviour callback it walks the Core Erlang of everything the
  callback can reach inside the surveyed application and records each
  construct or call the compiler does not handle. Unlike a model-checking
  run it does not stop at the first one, and it does not ask whether the
  site is reachable in a scenario.
  """

  alias GlaPlus.{Compiler, Loader}

  @callbacks [
    init: 1,
    handle_call: 3,
    handle_cast: 2,
    handle_info: 2,
    handle_continue: 2,
    terminate: 2,
    handle_event: 4
  ]

  @doc """
  Surveys the modules found in an `ebin` directory. Returns a map with one
  entry per callback: `%{module, callback, behaviour, issues: [category]}`.
  """
  def run(ebin, depth \\ :module) do
    Code.prepend_path(ebin)

    modules =
      ebin
      |> Path.join("*.beam")
      |> Path.wildcard()
      |> Enum.map(&(&1 |> Path.basename(".beam") |> String.to_atom()))

    defs = Map.new(modules, &{&1, load(&1)})
    app = MapSet.new(modules)

    for mod <- modules,
        # :module follows only calls inside the callback's own module;
        # :app follows calls into any module of the application.
        scope = if(depth == :app, do: app, else: MapSet.new([mod])),
        behaviour = behaviour(defs[mod]),
        behaviour != nil,
        {name, arity} <- @callbacks,
        def = defs[mod].funs[{name, arity}],
        def != nil,
        not default?(def) do
      issues = reach([{mod, name, arity}], MapSet.new(), [], defs, {scope, app})

      %{
        module: mod,
        callback: "#{name}/#{arity}",
        behaviour: behaviour,
        issues: Enum.uniq(issues)
      }
    end
  end

  @doc """
  Prices a concrete path: everything the given entry functions can reach
  inside the application, with each unsupported site's exact call or
  construct. Returns `[%{tier, category, detail, sites}]`, where `sites`
  are `"Mod.fun/arity:line"` strings.
  """
  def price(ebin, entries) do
    Code.prepend_path(ebin)

    modules =
      ebin
      |> Path.join("*.beam")
      |> Path.wildcard()
      |> Enum.map(&(&1 |> Path.basename(".beam") |> String.to_atom()))

    defs = Map.new(modules, &{&1, load(&1)})
    app = MapSet.new(modules)

    entries
    |> price_reach(MapSet.new(), [], defs, app)
    |> Enum.group_by(fn {tier, cat, detail, _site} -> {tier, cat, detail} end, &elem(&1, 3))
    |> Enum.map(fn {{tier, cat, detail}, sites} ->
      %{tier: tier, category: cat, detail: detail, sites: Enum.uniq(sites)}
    end)
    |> Enum.sort_by(&{&1.tier, &1.category, -length(&1.sites), &1.detail})
  end

  defp price_reach([], _seen, found, _defs, _app), do: found

  defp price_reach([{mod, name, arity} = mfa | rest], seen, found, defs, app) do
    cond do
      MapSet.member?(seen, mfa) ->
        price_reach(rest, seen, found, defs, app)

      def = defs[mod][:funs][{name, arity}] ->
        where = "#{inspect(mod)}.#{name}/#{arity}"

        {sites, calls} =
          :cerl_trees.fold(
            fn node, {sites, calls} ->
              case classify(node, mod, {app, app}) do
                :ok ->
                  {sites, calls}

                {:call, callee} ->
                  {sites, [callee | calls]}

                {:issue, {tier, cat}} ->
                  {[{tier, cat, detail(node), "#{where}:#{line(node)}"} | sites], calls}
              end
            end,
            {[], []},
            :cerl.fun_body(def)
          )

        price_reach(calls ++ rest, MapSet.put(seen, mfa), sites ++ found, defs, app)

      String.contains?(Atom.to_string(name), "$^") ->
        price_reach(rest, MapSet.put(seen, mfa), found, defs, app)

      true ->
        site = {:language, "no Core Erlang", "#{inspect(mod)}.#{name}/#{arity}", "-"}
        price_reach(rest, MapSet.put(seen, mfa), [site | found], defs, app)
    end
  end

  @doc false
  def detail(node) do
    case :cerl.type(node) do
      :call ->
        m = :cerl.call_module(node)
        f = :cerl.call_name(node)

        if :cerl.is_literal(m) and :cerl.is_literal(f),
          do:
            "#{inspect(:cerl.concrete(m))}.#{:cerl.concrete(f)}/#{length(:cerl.call_args(node))}",
          else: "computed call"

      :primop ->
        "primop #{:cerl.concrete(:cerl.primop_name(node))}"

      :literal ->
        "literal #{inspect(:cerl.concrete(node), limit: 3)}"

      other ->
        to_string(other)
    end
  end

  @doc false
  def line(node) do
    Enum.find_value(:cerl.get_ann(node), "?", fn
      {l, _} when is_integer(l) -> l
      l when is_integer(l) -> l
      _ -> nil
    end)
  end

  defp load(mod) do
    case Loader.core(mod) do
      {:ok, core} ->
        funs =
          Map.new(:cerl.module_defs(core), fn {n, d} ->
            {{:cerl.fname_id(n), :cerl.fname_arity(n)}, d}
          end)

        attrs =
          for {k, v} <- :cerl.module_attrs(core),
              :cerl.concrete(k) == :behaviour,
              b <- :cerl.concrete(v),
              do: b

        %{funs: funs, behaviours: attrs}

      :error ->
        %{funs: %{}, behaviours: []}
    end
  end

  defp behaviour(%{behaviours: bs}) do
    cond do
      GenServer in bs or :gen_server in bs -> :gen_server
      :gen_statem in bs -> :gen_statem
      true -> nil
    end
  end

  defp default?(def) do
    Enum.any?(:cerl.get_ann(def), fn
      {:file, f} -> String.ends_with?(to_string(f), "lib/elixir/lib/gen_server.ex")
      _ -> false
    end)
  end

  # Worklist over the functions a callback can reach inside the application.
  defp reach([], _seen, issues, _defs, _scope), do: issues

  defp reach([mfa | rest], seen, issues, defs, scope) do
    if MapSet.member?(seen, mfa) do
      reach(rest, seen, issues, defs, scope)
    else
      {mod, name, arity} = mfa

      case defs[mod][:funs][{name, arity}] do
        nil ->
          # Functions bound by a letrec (receive loops, comprehensions) are
          # reported where the letrec itself is seen.
          found =
            if String.contains?(Atom.to_string(name), "$^"),
              do: [],
              else: [{:language, "call to a function with no Core Erlang (#{name}/#{arity})"}]

          reach(rest, MapSet.put(seen, mfa), found ++ issues, defs, scope)

        def ->
          {found, calls} = scan(:cerl.fun_body(def), mod, scope)

          reach(calls ++ rest, MapSet.put(seen, mfa), found ++ issues, defs, scope)
      end
    end
  end

  # Returns {issue categories, in-scope functions called}.
  defp scan(body, mod, scope) do
    :cerl_trees.fold(
      fn node, {issues, calls} ->
        case classify(node, mod, scope) do
          :ok -> {issues, calls}
          {:call, mfa} -> {issues, [mfa | calls]}
          {:issue, category} -> {[category | issues], calls}
        end
      end,
      {[], []},
      body
    )
  end

  @doc false
  def classify(node, mod, scope) do
    case :cerl.type(node) do
      # closures and calls to them are compiled (effects inside them are not:
      # those show up as the calls they make)
      :fun ->
        :ok

      # receive is compiled (not inside closures or recursive functions),
      # other local loops as functions without effects
      :letrec ->
        :ok

      # compiled when the protected part has no effect; the census checks
      # that part separately
      :try ->
        :ok

      # compiled as the try it stands for
      :catch ->
        :ok

      # building a string is compiled; anything that needs the bytes, and
      # every binary pattern (the census tells those apart), is not
      :binary ->
        if Compiler.bytes_binary?(node),
          do: :ok,
          else: {:issue, {:language, "binaries and strings"}}

      :primop ->
        case :cerl.concrete(:cerl.primop_name(node)) do
          :match_fail ->
            :ok

          name
          when name in [
                 :recv_peek_message,
                 :remove_message,
                 :recv_next,
                 :recv_wait_timeout,
                 :timeout,
                 :bs_init_writable
               ] ->
            :ok

          name when name in [:raise, :build_stacktrace, :raw_raise] ->
            :ok

          name ->
            {:issue, {:language, "primop #{name}"}}
        end

      :apply ->
        op = :cerl.apply_op(node)

        with :var <- :cerl.type(op), {f, a} <- :cerl.var_name(op) do
          {:call, {mod, f, a}}
        else
          _ -> :ok
        end

      :call ->
        m = :cerl.call_module(node)
        f = :cerl.call_name(node)

        cond do
          # apply with its arguments written out, function_exported? with
          # name and arity written out
          Compiler.dynamic_call?(node) ->
            :ok

          :cerl.is_literal(m) and :cerl.is_literal(f) ->
            call(:cerl.concrete(m), :cerl.concrete(f), length(:cerl.call_args(node)), scope)

          # a call through a module or a function name held in a variable
          # is compiled as a choice among the scenario's modules and their
          # exported functions
          true ->
            :ok
        end

      :literal ->
        literal(:cerl.concrete(node))

      # A regular expression written in the code (from OTP 28 on the
      # struct is built around a call of re:import/1; before, it is a
      # literal): translated if the model's matcher has what it uses.
      :map ->
        fields =
          for pair <- :cerl.map_es(node),
              key = :cerl.map_pair_key(pair),
              val = :cerl.map_pair_val(pair),
              :cerl.is_literal(key) and :cerl.is_literal(val),
              into: %{},
              do: {:cerl.concrete(key), :cerl.concrete(val)}

        case fields do
          %{__struct__: Regex, source: source} when is_binary(source) ->
            regex(source, Map.get(fields, :opts, []))

          _ ->
            :ok
        end

      _ ->
        :ok
    end
  end

  defp regex(source, opts) do
    opts = if is_list(opts), do: opts, else: []

    try do
      GlaPlus.Models.Regex.check(source, opts)
    catch
      _, _ -> {:issue, {:pure, "a regular expression the model's matcher does not have"}}
    end
  end

  defp call(mod, fun, arity, {scope, app}) do
    cond do
      # (float arithmetic is an option of the scenario, not a translation)
      mod == :erlang and {fun, arity} in [{:/, 2}, {:float, 1}] ->
        {:issue, {:language, "floats"}}

      Compiler.supported_call?(mod, fun, arity) ->
        :ok

      MapSet.member?(scope, mod) ->
        {:call, {mod, fun, arity}}

      MapSet.member?(app, mod) ->
        {:issue, {:stub, "call into another module of the same application"}}

      true ->
        {:issue, group(mod, fun, arity)}
    end
  end

  # Groups an external call by the kind of work needed to support it:
  #   :language  translate more of the language
  #   :pure      pure library code: translate it or provide a TLA+ operator
  #   :runtime   an effect the kernel has to model
  #   :stub      environment; replace by a declared stub
  @process ~w(monitor demonitor link unlink exit process_flag spawn spawn_link spawn_monitor spawn_opt is_process_alive alias unalias whereis register unregister process_info garbage_collect hibernate group_leader node nodes monitor_node)a
  @timers ~w(send_after start_timer cancel_timer read_timer)a
  # (the wall clock and the hashes of the VM: what a scenario declares a
  # stub for, like the other clocks)
  @clock ~w(monotonic_time system_time unique_integer time_offset convert_time_unit timestamp now phash2 phash localtime universaltime date time)a
  @dynamic ~w(apply make_fun function_exported is_function)a
  @binary ~w(is_binary is_bitstring byte_size bit_size binary_part binary_to_atom binary_to_existing_atom atom_to_binary atom_to_list list_to_binary list_to_bitstring iolist_to_binary iolist_size integer_to_binary binary_to_integer integer_to_list list_to_atom list_to_integer binary_to_list term_to_binary binary_to_term split_binary float_to_binary list_to_existing_atom)a

  defp group(:erlang, fun, _arity) do
    cond do
      fun in @process -> {:runtime, "monitors, links, exit signals, spawn, process flags"}
      fun in @timers -> {:runtime, "timers (send_after, start_timer, cancel)"}
      fun == :make_ref -> {:runtime, "make_ref"}
      fun in [:put, :get, :erase, :get_keys] -> {:runtime, "process dictionary"}
      fun in @clock -> {:stub, "clock, unique integers, hashing"}
      fun in @dynamic -> {:language, "dynamic calls (computed module, apply, function_exported?)"}
      fun in @binary -> {:language, "binaries and strings"}
      fun in [:error, :raise, :nif_error] -> {:language, "try / rescue / catch / after, raise"}
      fun in [:is_float, :float, :round, :trunc, :/] -> {:language, "floats"}
      true -> {:pure, "more pure :erlang BIFs (++, --, min, max, is_*, rem, setelement, ...)"}
    end
  end

  defp group(Process, fun, _) when fun in [:put, :get, :delete, :get_keys],
    do: {:runtime, "process dictionary"}

  defp group(Process, fun, _) when fun in [:send_after, :cancel_timer, :read_timer],
    do: {:runtime, "timers (send_after, start_timer, cancel)"}

  defp group(Process, _, _), do: {:runtime, "monitors, links, exit signals, spawn, process flags"}
  defp group(:ets, _, _), do: {:runtime, "ETS"}
  defp group(:persistent_term, _, _), do: {:runtime, "persistent_term"}
  defp group(mod, _, _) when mod in [:atomics, :counters], do: {:runtime, "atomics / counters"}

  defp group(mod, _, _)
       when mod in [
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
              :sys
            ],
       do:
         {:runtime, "other OTP calls (start/stop, Supervisor, Task, Agent, gen_statem, proc_lib)"}

  defp group(mod, _, _) when mod in [Registry, :pg, :pg2, :global, :global_group],
    do: {:runtime, "Registry / pg / global"}

  defp group(mod, _, _) when mod in [Node, :net_kernel, :erpc, :rpc, :erl_epmd],
    do: {:runtime, "distribution (Node, rpc)"}

  defp group(mod, _, _) when mod in [Enum, Stream, :lists, List, Range],
    do: {:pure, "Enum / List / :lists"}

  defp group(mod, _, _) when mod in [Map, Keyword, :maps, MapSet, Access, :proplists, Tuple],
    do: {:pure, "Map / Keyword / MapSet / Access"}

  defp group(mod, _, _)
       when mod in [:queue, :gb_trees, :gb_sets, :sets, :ordsets, :orddict, :dict, :array],
       do: {:pure, "Erlang data structures (:queue, :gb_trees, :sets)"}

  defp group(mod, _, _) when mod in [Kernel, Integer, Atom, Function, Bitwise, :math],
    do: {:pure, "Kernel / Integer / Atom helpers"}

  defp group(mod, _, _)
       when mod in [
              String,
              :binary,
              String.Chars,
              Inspect,
              Inspect.Algebra,
              :unicode,
              :io_lib,
              :string,
              List.Chars,
              Base,
              Float,
              :re,
              Regex,
              :erl_scan,
              URI
            ],
       do: {:language, "binaries and strings"}

  defp group(mod, _, _)
       when mod in [
              Logger,
              :logger,
              :telemetry,
              :error_logger,
              IO,
              :io,
              Exception,
              Macro,
              Code,
              :code,
              Module,
              :erts_debug,
              :erl_eval,
              :elixir,
              :elixir_config
            ],
       do: {:stub, "logging, telemetry, IO, inspection of code"}

  defp group(mod, _, _)
       when mod in [
              System,
              :os,
              :rand,
              :crypto,
              :timer,
              :calendar,
              DateTime,
              NaiveDateTime,
              Date,
              Time,
              Application,
              :application,
              :application_controller,
              :init,
              :erts_internal
            ],
       do: {:stub, "system: time, random, application env, OS"}

  defp group(mod, _, _)
       when mod in [
              :gen_tcp,
              :ssl,
              :inet,
              :gen_udp,
              :socket,
              Port,
              File,
              :file,
              :filename,
              Path,
              :prim_file
            ],
       do: {:stub, "sockets, ports, files"}

  defp group(mod, _, _) do
    if String.ends_with?(Atom.to_string(mod), "Error"),
      do: {:language, "try / rescue / catch / after, raise"},
      else: {:stub, "other libraries"}
  end

  # (floats are an option of the scenario, floats: :fractions, with another
  # arithmetic than a double's: not counted as translated)
  defp literal(f) when is_float(f), do: {:issue, {:language, "floats"}}

  # &Mod.fun/arity is a closure that makes the call; any other function
  # in a literal has no source to translate
  defp literal(f) when is_function(f) do
    if :erlang.fun_info(f, :type) == {:type, :external},
      do: :ok,
      else: {:issue, {:language, "closures (fn, &, and calling them)"}}
  end

  # Printable strings are opaque values the compiler already handles.
  defp literal(b) when is_bitstring(b) do
    if is_binary(b),
      do: :ok,
      else: {:issue, {:language, "binaries and strings"}}
  end

  defp literal(%Regex{source: source, opts: opts}) when is_binary(source), do: regex(source, opts)

  defp literal(_), do: :ok

  # ------------------------------------------------------------------
  # Reporting

  @tiers [
    language: "LANGUAGE (translate more constructs)",
    pure: "PURE LIBRARY CODE (translate or provide operators)",
    runtime: "RUNTIME EFFECTS (the kernel has to model them)",
    stub: "ENVIRONMENT (declare a stub)"
  ]

  @doc "Text report for `{name, rows}` pairs."
  def report(projects) do
    all = Enum.flat_map(projects, &elem(&1, 1))
    total = length(all)
    pct = fn n -> String.pad_leading("#{round(100 * n / max(total, 1))}%", 4) end

    per_project =
      Enum.map(projects, fn {name, rows} ->
        mods = rows |> Enum.map(&{&1.module, &1.behaviour}) |> Enum.uniq()

        "  #{String.pad_trailing(name, 15)} #{Enum.count(mods, &(elem(&1, 1) == :gen_server))} GenServer + " <>
          "#{Enum.count(mods, &(elem(&1, 1) == :gen_statem))} gen_statem modules, #{length(rows)} callbacks, " <>
          "#{Enum.count(rows, &(&1.issues == []))} translatable today"
      end)

    tiers =
      Enum.flat_map(@tiers, fn {tier, title} ->
        lines =
          all
          |> Enum.flat_map(fn row -> for {^tier, cat} <- row.issues, do: cat end)
          |> Enum.frequencies()
          |> Enum.sort_by(fn {_, n} -> -n end)
          |> Enum.map(fn {cat, n} ->
            "  #{String.pad_leading(to_string(n), 4)} #{pct.(n)}  #{cat}"
          end)

        blocked = Enum.count(all, fn row -> Enum.any?(row.issues, &(elem(&1, 0) == tier)) end)
        ["", "#{title}: #{blocked} of #{total} callbacks need something here"] ++ lines
      end)

    # One plausible order of work; each line adds to the ones above it.
    plan = [
      {"pure library code (Map, Keyword, Enum, lists, :queue, BIFs)", &(elem(&1, 0) == :pure)},
      {"closures, recursion, comprehensions",
       &(elem(&1, 1) =~ ~r/^(closures|recursion|comprehensions)/)},
      {"try / raise, dynamic calls, floats", &(elem(&1, 1) =~ ~r/^(try|dynamic|floats)/)},
      {"binaries and strings", &(elem(&1, 1) =~ ~r/^binaries/)},
      {"stubs for the environment", &(elem(&1, 0) == :stub)},
      {"monitors, links, exits, spawn, timers, make_ref",
       &(elem(&1, 1) =~ ~r/^(monitors|timers|make_ref)/)},
      {"ETS and process dictionary",
       &(elem(&1, 1) =~ ~r/^(ETS|process dictionary|persistent_term|atomics)/)},
      {"remaining OTP calls, raw receive, Registry", fn _ -> true end}
    ]

    {_, cumulative} =
      Enum.reduce(plan, {[], []}, fn {label, pred}, {preds, lines} ->
        preds = [pred | preds]

        ok =
          Enum.count(all, fn row ->
            Enum.all?(row.issues, fn i -> Enum.any?(preds, & &1.(i)) end)
          end)

        {preds, lines ++ ["  #{String.pad_leading(to_string(ok), 4)} #{pct.(ok)}  + #{label}"]}
      end)

    today = Enum.count(all, &(&1.issues == []))

    cumulative =
      ["  #{String.pad_leading(to_string(today), 4)} #{pct.(today)}  today"] ++ cumulative

    Enum.join(
      ["Projects"] ++
        per_project ++
        tiers ++
        ["", "Callbacks translatable as work is added, in one plausible order"] ++ cumulative,
      "\n"
    )
  end
end
