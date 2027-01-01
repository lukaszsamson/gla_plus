defmodule Fix.NotExported do
  # Functions that their module does not export, on Elixir 1.19 to 1.21 and
  # OTP 27 to 29, with arguments for which the function itself would return.
  @fun Macro.escape(&Function.identity/1)
  @private [
    {Enum, :drop_list, [[1, 2], 1]},
    {Enum, :take_list, [[1, 2], 1]},
    {Enum, :aggregate_list, [[1, 2], 1, @fun]},
    {Enum, :any_list, [[true]]},
    {Keyword, :delete_key, [[a: 1], :a]},
    {Keyword, :get_values, [[a: 1], :a, 0]},
    {List, :do_insert_at, [[1], 0, 2]},
    {List, :compact_reverse, [[1], []]},
    {Regex, :safe_run, [1, "a", []]},
    {Regex, :escape, ["a", 1, "a"]},
    {Registry, :key_info!, [:names]},
    {URI, :nilify, [""]},
    {URI, :unpercent, ["a", "", false]},
    {Integer, :gcd_positive, [4, 6]},
    {Agent.Server, :get_initial_call, [@fun]},
    {Agent.Server, :initial_call, [Macro.escape({Enum, :count, []})]},
    {GenServer, :cast_msg, [1]},
    {:lists, :sum, [[1, 2], 0]},
    {:lists, :max, [[1, 2], 0]},
    {:lists, :foldl_1, [@fun, 0, []]},
    {:maps, :error_type, [Macro.escape(%{})]},
    {:maps, :to_list_internal, [:none]},
    {:queue, :get, [[1], [2]]},
    {:sets, :mk_seg, [16]},
    {:proplists, :flatten, [[1, 2]]},
    {:pg, :ensure_local, [[]]},
    {:global, :node_list, [[]]}
  ]
  # ... and functions that are nowhere in it
  @absent [
    {Enum, :no_such_function, [1]},
    {Enum, :reverse, [1, 2, 3, 4, 5]},
    {Process, :no_such_function, []},
    {:erlang, :no_such_function, [1]},
    {:lists, :behaviour_info, [:callbacks]},
    {:lists, :__info__, [:functions]}
  ]
  @calls Enum.with_index(@private ++ @absent)
  @compile {:no_warn_undefined, for({{m, f, args}, _} <- @calls, do: {m, f, length(args)})}

  def private, do: unquote(Macro.escape(for {m, f, args} <- @private, do: {m, f, length(args)}))
  def absent, do: unquote(Macro.escape(for {m, f, args} <- @absent, do: {m, f, length(args)}))

  defp name(e), do: {:undef, e.module, e.function, e.arity}

  for {{m, f, args}, i} <- @calls do
    defp remote(unquote(i)) do
      {:returned, unquote(m).unquote(f)(unquote_splicing(args))}
    rescue
      e in UndefinedFunctionError -> name(e)
    end

    defp applied(unquote(i)) do
      {:returned, apply(unquote(m), unquote(f), unquote(args))}
    rescue
      e in UndefinedFunctionError -> name(e)
    end

    defp with_list(unquote(i)) do
      list = same(unquote(args))
      {:returned, apply(unquote(m), unquote(f), list)}
    rescue
      e in UndefinedFunctionError -> name(e)
    end

    defp captured(unquote(i)) do
      fun = Function.capture(unquote(m), unquote(f), unquote(length(args)))
      {:returned, fun.(unquote_splicing(args))}
    rescue
      e in UndefinedFunctionError -> name(e)
    end

    defp computed(unquote(i)) do
      name = same(unquote(f))
      {:returned, apply(unquote(m), name, unquote(args))}
    rescue
      e in UndefinedFunctionError -> name(e)
    end
  end

  def same(x), do: x

  for form <- [:remote, :applied, :with_list, :captured, :computed] do
    def all(unquote(form)),
      do: unquote(for {_, i} <- @calls, do: quote(do: unquote(form)(unquote(i))))
  end

  def uncaught, do: Enum.drop_list([1, 2], 1)

  # `&Mod.fun/arity` written out, handed on and called by a library function
  def mapped do
    Enum.map([[true]], &Enum.any_list/1)
  rescue
    e in UndefinedFunctionError -> name(e)
  end

  def caught do
    try do
      :lists.sum([1, 2], 0)
    catch
      kind, reason -> {kind, reason}
    end
  end

  def guarded do
    {function_exported?(Enum, :drop_list, 2), function_exported?(Enum, :drop, 2),
     function_exported?(:lists, :sum, 2), function_exported?(:pg, :ensure_local, 1),
     function_exported?(:pg, :get_members, 2), function_exported?(Registry, :info!, 1)}
  end

  def guarded_call do
    if function_exported?(Enum, :drop_list, 2),
      do: Enum.drop_list([1, 2], 1),
      else: Enum.drop([1, 2], 1)
  end

  def spawned do
    {pid, ref} = spawn_monitor(Enum, :drop_list, [[1, 2], 1])

    receive do
      {:DOWN, ^ref, :process, ^pid, {reason, stack}} -> {reason, is_list(stack)}
    end
  end

  # the library calls these itself, inside the module
  def inside do
    {Enum.drop([1, 2, 3], 1), Keyword.delete([a: 1, b: 2], :a), List.insert_at([1], 0, 2),
     Regex.run(~r/b/, "abc"), :lists.sum([1, 2]), Enum.any?([nil, 1]), Integer.gcd(4, 6),
     URI.decode("a%20b"), :proplists.get_value(:a, [:a])}
  end

  def inside_agent do
    {:ok, pid} = Agent.start_link(fn -> 1 end)
    Agent.get(pid, &(&1 + 1))
  end

  def result(v), do: v.result.c1
end
