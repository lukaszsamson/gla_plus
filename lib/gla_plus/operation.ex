defmodule GlaPlus.Operation do
  @moduledoc """
  Marks where an operation of a process begins and ends, for the laws that
  are about one operation and not about a whole run:
  `GlaPlus.Laws.resources_released/2`, `GlaPlus.Laws.no_stale_routing/2` and
  `GlaPlus.Laws.covers_operation/1`.

      GlaPlus.Operation.run(:fetch, fn -> MyClient.fetch(server) end)

  The operation is over when the function returns, raises, throws or exits
  (a call that timed out does that). It is not over when the process is
  killed in it.

  `begin/1` and `finish/0` do the same without a function. Use them around
  code that uses shared ETS tables: what a function that is passed on does
  with such tables is one step of the model (the check then says so and is
  not exhaustive). An operation whose code raises between the two is not over
  until `finish/0` is called.

  The mark is an entry in the process dictionary (`:gla_operation`), so the program does on the
  BEAM what it does in the model, and no other process is told: a ledger, as
  `GlaPlus.Laws.exclusive_execution/1` has one, takes messages of its own,
  which would move the ends of the operation. After each mark the process
  makes a reference, which is a step of its own in the model. An operation
  within another one belongs to both.

  A scenario with one of the laws reads this module by itself. One that has
  none, for a program with marks, needs it in `modules:`.
  """

  @key :gla_operation
  @kinds [
    :monitors,
    :aliases,
    :timers,
    :links,
    :processes,
    :tables,
    :names,
    :messages
  ]

  @doc "Runs `fun` as the operation `name` of the calling process, and returns what it returns."
  @spec run(term(), (-> result)) :: result when result: var
  def run(name, fun) do
    __MODULE__.begin(name)

    try do
      fun.()
    after
      finish()
    end
  end

  @doc "The operation `name` of the calling process begins."
  @spec begin(term()) :: :ok
  def begin(name) do
    Process.put(@key, [name | Process.get(@key, [])])
    step()
    :ok
  end

  @doc "The operation that began last, and is not over, is over."
  @spec finish() :: :ok
  def finish do
    [_ | outer] = Process.get(@key)
    Process.put(@key, outer)
    step()
    :ok
  end

  # What comes before the mark and what comes after it are different steps of
  # the model. (The reference is stored since the Erlang compiler leaves out a
  # make_ref whose result nobody uses.)
  defp step, do: Process.put(:gla_operation_mark, make_ref())

  @doc false
  def kinds, do: @kinds

  # The laws, called with the view. view.gla_left, view.gla_completed and
  # view.gla_stale are there for them only (priv/tla/GlaOperations.inc and
  # GlaRoutes.inc say what is in them).

  @doc "Nothing that a completed operation made is left (`GlaPlus.Laws.resources_released/2`)."
  @spec released(map(), :all | [term()], [atom() | {term(), atom()}], nil | {module(), atom()}) ::
          boolean()
  def released(view, names, allow, nil), do: none_left?(view.gla_left, names, allow, [])

  def released(view, names, allow, {mod, fun}),
    do: none_left?(view.gla_left, names, allow, apply(mod, fun, [view]))

  defp none_left?([], _names, _allow, _keep), do: true

  defp none_left?([{_process, name, kind, what} | rest], names, allow, keep) do
    (not named?(name, names) or allowed?(name, kind, allow) or :lists.member(what, keep)) and
      none_left?(rest, names, allow, keep)
  end

  @doc "No operation was sent to a retired owner (`GlaPlus.Laws.no_stale_routing/2`)."
  @spec routed(map(), {module(), atom()}, :all | [term()], :retired | :replaced) :: boolean()
  def routed(view, _owners, names, confirmed), do: none_stale?(view.gla_stale, names, confirmed)

  defp none_stale?([], _names, _confirmed), do: true

  defp none_stale?([{_process, name, _owner, _fate, replaced} | rest], names, confirmed) do
    (not named?(name, names) or (confirmed == :replaced and not replaced)) and
      none_stale?(rest, names, confirmed)
  end

  @doc "For `cover:`: a living process has completed the operation (`GlaPlus.Laws.covers_operation/1`)."
  @spec completed(map(), term()) :: boolean()
  def completed(view, name), do: any_named?(view.gla_completed, name)

  defp any_named?([], _name), do: false

  defp any_named?([{_process, done} | rest], name),
    do: named?(done, [name]) or any_named?(rest, name)

  @doc false
  # (an operation {tag, key} is meant by its tag too)
  def named?(_name, :all), do: true

  def named?({tag, _key} = name, names),
    do: :lists.member(name, names) or :lists.member(tag, names)

  def named?(name, names), do: :lists.member(name, names)

  @doc false
  def allowed?(_name, _kind, []), do: false

  def allowed?(name, kind, [{of, kind} | rest]),
    do: named?(name, [of]) or allowed?(name, kind, rest)

  def allowed?(_name, kind, [kind | _rest]), do: true
  def allowed?(name, kind, [_ | rest]), do: allowed?(name, kind, rest)
end
