defmodule GlaPlus.Diff.Probes do
  @moduledoc false

  alias GlaPlus.{Diff, Scenario, TLC}

  # Only the built-in catalogs supply source. User input selects a
  # target by exact name and optionally a single case number.
  def run(catalog, target, index, timeout, report) do
    targets = catalog.targets()

    selected =
      case {target, index} do
        {"all", nil} ->
          targets

        {t, _} ->
          if t in targets,
            do: [t],
            else: raise(ArgumentError, "choose one of: all, " <> Enum.join(targets, ", "))
      end

    for t <- selected, reduce: %{same: 0, different: 0, incomplete: 0} do
      counts ->
        rows =
          after_difference(counts, fn -> catalog.probes(t) end)
          |> Enum.with_index(1)
          |> Enum.filter(fn {_, i} -> is_nil(index) or i == index end)

        if rows == [], do: raise(ArgumentError, "no case #{index} for #{t}")

        rows
        |> Enum.chunk_every(12)
        |> Enum.reduce(counts, fn group, acc ->
          results = after_difference(acc, fn -> batch(t, group, timeout, catalog.helpers(t)) end)

          Enum.zip_reduce(group, results, acc, fn {{args, _}, id}, result, total ->
            report.(t, id, args, result)
            status = if result == :same, do: :same, else: elem(result, 0)
            Map.update!(total, status, &(&1 + 1))
          end)
        end)
    end
  end

  # Once a difference has been reported a later command error must
  # still be printed, but must not change the exit status to 3.
  defp after_difference(%{different: 0}, fun), do: fun.()

  defp after_difference(_, fun) do
    fun.()
  catch
    {:unexpected_cases, _, _, _} = reason -> throw(reason)
    kind, reason -> throw({:interrupted_sweep, Exception.format(kind, reason, __STACKTRACE__)})
  end

  # An unsupported branch or a bound stops the entire search. Split only
  # that group. Never count an incomplete case as a successful comparison.
  defp batch(target, group, timeout, helpers) do
    ids = Enum.map(group, &elem(&1, 1))

    name =
      "probe_#{String.replace(target, ~r/[^a-zA-Z0-9_]/, "_")}_#{hd(ids)}_#{List.last(ids)}"

    path =
      Path.join([
        TLC.work_dir(),
        "diff",
        "#{System.pid()}-#{System.unique_integer([:positive])}.ex"
      ])

    File.mkdir_p!(Path.dirname(path))

    result =
      try do
        File.write!(path, source(group, ids, helpers))
        compare(path, name, ids, timeout)
      after
        File.rm(path)
      end

    case result do
      {:ok, results} ->
        results

      {:unexpected, extra} ->
        throw({:unexpected_cases, target, ids, extra})

      {:incomplete, _} = reason when length(group) == 1 ->
        [reason]

      {:incomplete, _} ->
        {left, right} = Enum.split(group, div(length(group), 2))
        batch(target, left, timeout, helpers) ++ batch(target, right, timeout, helpers)
    end
  end

  defp compare(path, name, ids, timeout) do
    s =
      Scenario.new(%{
        name: name,
        files: [path],
        clients: [client: {GlaPlus.OptionProbe, :run, []}],
        keep_alive: [:client],
        clock: :quiet,
        bounds: %{max_int: 100_000, max_spawns: 2, max_stack: 30, max_call_timeouts: 1}
      })

    Diff.run_cases(s, ids, timeout)
  end

  defp source(group, ids, helpers) do
    clauses =
      for {{_, expression}, i} <- group do
        """
        def probe(#{i}) do
          #{expression}
        catch
          kind, reason -> {kind, reason}
        end
        """
      end

    """
    defmodule GlaPlus.OptionProbe.Server do
      use GenServer
      def init(value), do: {:ok, value}
    end

    defmodule GlaPlus.OptionProbe.Machine do
      @behaviour :gen_statem
      def callback_mode, do: :handle_event_function
      def init(value), do: {:ok, :ready, value}
      def handle_event(_, _, _, _), do: :keep_state_and_data
    end

    defmodule GlaPlus.OptionProbe do
      #{helpers}
      def input(value), do: value
      def run do
        id = GlaPlus.Model.choose(#{inspect(ids, charlists: :as_lists)})
        {id, probe(id)}
      end
      #{clauses}
    end
    """
  end
end
