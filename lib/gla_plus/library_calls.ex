defmodule GlaPlus.LibraryCalls do
  @moduledoc false
  # Which functions the code of an installed library function calls, however
  # far down. The compiler has operators and functions of its own in place
  # of some library functions. Nothing that such a function calls is seen
  # there, so a stub of it, or another module given in `ebin:`, would
  # replace nothing (docs/STEP41.md, step 224).
  #
  # Read from the installed BEAM files, which do not change while the VM
  # runs: what was read is kept.

  # Not looked into from another function: logging, and the text of an
  # error. (A stub of one of these functions itself is seen.)
  @leaves [
    IO,
    Logger,
    :logger,
    :error_logger,
    Code,
    :code,
    :elixir_errors,
    :elixir_config,
    Application,
    :application,
    Inspect,
    Inspect.Algebra,
    Exception,
    Protocol,
    :io_lib,
    :elixir_erl_pass
  ]

  # The implementations that the model has (GlaPlus.Compiler).
  @enumerables [
    Enumerable.List,
    Enumerable.Map,
    Enumerable.Range,
    Enumerable.MapSet,
    Enumerable.Function,
    Enumerable.Stream
  ]

  @printed [Atom, BitString, Integer, Float, List]

  @doc "The functions reached from `mfa`, without `mfa` itself."
  @spec reach(mfa()) :: [mfa()]
  def reach(mfa) do
    key = {__MODULE__, :reach, mfa}

    case :persistent_term.get(key, nil) do
      nil ->
        found = go(next(mfa), MapSet.new())
        list = for {m, _, _} = called <- found, called != mfa, m != nil, do: called
        :persistent_term.put(key, list)
        list

      list ->
        list
    end
  end

  @doc "The same for the calls in the Core Erlang of one function of `mod`."
  def reach_of(tree, mod), do: tree |> calls_in(mod) |> go(MapSet.new()) |> MapSet.to_list()

  defp go([], seen), do: seen

  defp go([mfa | rest], seen) do
    cond do
      MapSet.member?(seen, mfa) -> go(rest, seen)
      leaf?(mfa) -> go(rest, MapSet.put(seen, mfa))
      true -> go(next(mfa) ++ rest, MapSet.put(seen, mfa))
    end
  end

  defp leaf?({Kernel, :inspect, _}), do: true
  defp leaf?({_, :exception, 1}), do: true
  defp leaf?({mod, _, _}), do: mod in @leaves

  defp next({Enumerable, fun, arity}) when fun in [:reduce, :count, :member?, :slice],
    do: for(mod <- @enumerables, do: {mod, fun, arity})

  defp next({mod, fun, arity}) do
    # (a BIF: the code in the BEAM file is not what runs)
    if :erlang.is_builtin(mod, fun, arity),
      do: [],
      else: Map.get(calls(mod), {fun, arity}, [])
  end

  defp calls(mod) do
    key = {__MODULE__, :calls, mod}

    case :persistent_term.get(key, nil) do
      nil ->
        calls =
          case installed_core(mod) do
            {:ok, core} ->
              Map.new(:cerl.module_defs(core), fn {name, def} ->
                {{:cerl.fname_id(name), :cerl.fname_arity(name)}, calls_in(def, mod)}
              end)

            :error ->
              %{}
          end

        :persistent_term.put(key, calls)
        calls

      calls ->
        calls
    end
  end

  defp installed_core(mod) do
    with {^mod, bin, _file} <- :code.get_object_code(mod),
         {:ok, {^mod, [debug_info: {:debug_info_v1, backend, data}]}} <-
           :beam_lib.chunks(bin, [:debug_info]),
         {:ok, core} <- backend.debug_info(:core_v1, mod, data, []) do
      {:ok, core}
    else
      _ -> :error
    end
  end

  defp calls_in(tree, mod) do
    :cerl_trees.fold(
      fn node, acc ->
        case :cerl.type(node) do
          :call ->
            {m, f} = {:cerl.call_module(node), :cerl.call_name(node)}
            arity = :cerl.call_arity(node)

            cond do
              not :cerl.is_literal(f) -> acc
              :cerl.is_literal(m) -> [{:cerl.concrete(m), :cerl.concrete(f), arity} | acc]
              true -> dispatched(mod, :cerl.concrete(f), arity) ++ acc
            end

          :var ->
            case :cerl.var_name(node) do
              {f, a} when is_atom(f) and is_integer(a) -> [{mod, f, a} | acc]
              _ -> acc
            end

          :literal ->
            captures(:cerl.concrete(node)) ++ acc

          _ ->
            acc
        end
      end,
      [],
      tree
    )
    |> Enum.uniq()
  end

  # `module.fun(...)` with the module in a variable: the implementation of a
  # protocol. (Enum calls the one that Enumerable.count/1 and the like
  # name.) Of any other nothing is known: a callback of the scenario.
  defp dispatched(Enum, fun, arity), do: for(mod <- @enumerables, do: {mod, fun, arity})

  defp dispatched(mod, fun, arity) when mod in [String.Chars, List.Chars],
    do: for(type <- @printed, do: {Module.concat(mod, type), fun, arity})

  defp dispatched(_mod, _fun, _arity), do: []

  defp captures(f) when is_function(f) do
    info = Function.info(f)
    if info[:type] == :external, do: [{info[:module], info[:name], info[:arity]}], else: []
  end

  defp captures(t) when is_tuple(t), do: t |> Tuple.to_list() |> captures()
  defp captures([h | t]), do: captures(h) ++ captures(t)
  defp captures(m) when is_map(m), do: m |> :maps.to_list() |> captures()
  defp captures(_), do: []
end
