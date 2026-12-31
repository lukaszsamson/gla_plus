defmodule GlaPlus.ModelBatch do
  @moduledoc """
  Share one TLC startup between small single-client checks. Each branch
  starts from the same initial state and tags its result, so even identical
  answers from two cases have to be reached separately. Only group cases
  with the same options and a client that always returns.
  """

  alias GlaPlus.{Check, TLC}
  alias GlaPlus.TLC.Value

  # Owned by setup_all. Tests in one module run serially, in any order.
  def new, do: :ets.new(__MODULE__, [:public])

  # Start the search only if a test that uses it was selected. Cache any
  # returned result. A raise or exit leaves nothing for the next test.
  def fetch(table, key, search) do
    case :ets.lookup(table, key) do
      [] ->
        result = search.()
        :ets.insert(table, {key, result})
        result

      [{_, result}] ->
        result
    end
  end

  # Only zero-argument functions with no expected exits share a search.
  # Keep the fast-tier example and any other checks in the file independent.
  def functions(cases, fast) do
    entries =
      Enum.map(cases, fn
        fun when is_atom(fun) -> {fun, []}
        {fun, exits} -> {fun, exits}
      end)

    {alone, batch} = Enum.split_with(entries, fn {fun, exits} -> fun == fast or exits != [] end)
    singles = for {fun, exits} <- alone, do: {fun, {:single, exits}}
    singles ++ calls(Keyword.keys(batch), [])
  end

  def calls(funs, separate) do
    cases = Enum.map(funs, &{&1, &1, []})
    for group <- groups(cases, separate), {fun, _, _} <- group, do: {fun, group}
  end

  def function(_table, spec, mod, fun, {:single, exits}), do: single(spec, mod, fun, exits)

  def function(table, spec, mod, fun, group) do
    {r, results} = run(table, spec, mod, group, fun)
    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  def single(spec, mod, fun, exits) do
    r = check(Map.put(spec, :expect_exit, exits), fun, {mod, fun, []})

    results =
      for obs <- r.terminals || [] do
        case Value.get(obs, {:mv, "c1"}) do
          ["ok", v] -> Value.to_elixir(v)
          ["exit", v] -> {:exit, Value.to_elixir(v)}
        end
      end

    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  def indexed(cases, separate) do
    groups(numbered(cases), separate)
  end

  # Keep the fast-tier prefix in its own search. Larger groups are useful
  # for small, repetitive tables, but should not pull full rows into fast.
  def tiered(cases, prefix, size) do
    {fast, full} = Enum.split(numbered(cases), prefix)
    [fast | Enum.chunk_every(full, size)]
  end

  defp numbered(cases) do
    Enum.with_index(cases, fn {fun, args}, i -> {i, fun, args} end)
  end

  def groups(cases, separate) do
    {alone, batch} = Enum.split_with(cases, &(elem(&1, 0) in separate))
    Enum.map(alone, &[&1]) ++ Enum.chunk_every(batch, 8)
  end

  def run(_table, spec, mod, [{id, fun, args}], id) do
    r = check(spec, id, {mod, fun, args})
    {r, values(r)}
  end

  def run(table, spec, mod, group, id) do
    {r, answers} =
      fetch(table, {spec, mod, group}, fn ->
        r = batch(spec, mod, group)
        ids = Map.new(Enum.with_index(group, 1), fn {{key, _, _}, i} -> {i, key} end)
        answers = Enum.group_by(values(r), fn {i, _} -> Map.fetch!(ids, i) end, &elem(&1, 1))
        {r, answers}
      end)

    {r, Map.get(answers, id, [])}
  end

  defp values(r) do
    for obs <- r.terminals || [] do
      ["ok", v] = Value.get(obs, {:mv, "c1"})
      Value.to_elixir(v)
    end
  end

  defp check(spec, id, entry) do
    Check.run(
      Map.merge(spec, %{
        name: "#{spec.name}_#{id}",
        clients: [c1: entry],
        props: "scenarios/results_props.tla",
        observe: true
      })
    )
  end

  defp batch(spec, mod, [{first, _, _} | _] = group) do
    wrapper = Module.concat(mod, "Batch#{first}")
    path = Path.join([TLC.work_dir(), "batches", "#{System.pid()}", "#{wrapper}.ex"])
    File.mkdir_p!(Path.dirname(path))

    clauses =
      for {{_, fun, args}, i} <- Enum.with_index(group, 1) do
        call = {{:., [], [mod, fun]}, [], Macro.escape(args)}
        "#{i} -> {#{i}, #{Macro.to_string(call)}}\n"
      end

    File.write!(path, """
    defmodule #{inspect(wrapper)} do
      def run do
        case GlaPlus.Model.choose(#{inspect(Enum.to_list(1..length(group)))}) do
          #{clauses}
        end
      end
    end
    """)

    check(%{spec | files: spec.files ++ [path]}, first, {wrapper, :run, []})
  end
end
