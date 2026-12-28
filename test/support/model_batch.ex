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

  def indexed(cases, separate) do
    cases |> Enum.with_index(fn {fun, args}, i -> {i, fun, args} end) |> groups(separate)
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
    key = {spec, mod, group}

    {r, answers} =
      case :ets.lookup(table, key) do
        [] ->
          r = batch(spec, mod, group)

          ids = Map.new(Enum.with_index(group, 1), fn {{key, _, _}, i} -> {i, key} end)
          answers = Enum.group_by(values(r), fn {i, _} -> Map.fetch!(ids, i) end, &elem(&1, 1))

          :ets.insert(table, {key, r, answers})
          {r, answers}

        [{_, r, answers}] ->
          {r, answers}
      end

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
