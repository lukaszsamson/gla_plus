defmodule GlaPlus.CheckRecorder do
  @moduledoc """
  An ExUnit formatter that writes down the result of every
  `GlaPlus.Check.run/1`, `run/2` and `run_many/1` in a test run, and the comparison
  of two such records. For changes to the kernel or to how TLC runs,
  scripts/compare_checks.sh runs the same tests in two checkouts
  and compares the results.

  The record is a file of Erlang terms, GLA_CHECKS: `{{scenario name, n},
  result}`, the n-th check of that name.
  """
  use GenServer
  # The script loads this formatter in the older checkout to record
  # the checks. Only the current checkout compares them.
  @compile {:no_warn_undefined, GlaPlus.Comparison}

  @impl true
  def init(_opts) do
    # (a tracer of its own, which must not be a process that is traced)
    me = self()
    tracer = spawn_link(fn -> collect(me, []) end)
    :erlang.trace(:all, true, [:call, {:tracer, tracer}])
    # (a pattern for a module that is not loaded matches nothing)
    Code.ensure_loaded!(GlaPlus.Check)
    # All paths, including an independently retried group, report each
    # finished result exactly once here. Older trees only have run/1 or run/2.
    if function_exported?(GlaPlus.Check, :run_many, 1) do
      1 = :erlang.trace_pattern({GlaPlus.Check, :log_timing, 3}, true, [:local])
    else
      arity = if function_exported?(GlaPlus.Check, :run, 2), do: 2, else: 1

      1 =
        :erlang.trace_pattern({GlaPlus.Check, :run, arity}, [{:_, [], [{:return_trace}]}], [
          :local
        ])
    end

    {:ok, tracer}
  end

  @impl true
  def handle_cast({:suite_finished, _}, tracer) do
    :erlang.trace(:all, false, [:call])
    delivered = :erlang.trace_delivered(:all)

    receive do
      {:trace_delivered, :all, ^delivered} -> :ok
    end

    send(tracer, :done)

    receive do
      {:results, []} ->
        :ok

      {:results, results} ->
        File.write!(System.fetch_env!("GLA_CHECKS"), :erlang.term_to_binary(numbered(results)))
    end

    {:noreply, tracer}
  end

  def handle_cast(_event, tracer), do: {:noreply, tracer}

  # (one check open per process)
  defp collect(parent, results, open \\ %{}) do
    receive do
      {:trace, _, :call, {GlaPlus.Check, :log_timing, [scenario, result, _]}} ->
        collect(parent, [{scenario.name, result} | results], open)

      {:trace, pid, :call, {GlaPlus.Check, :run, [scenario | _]}} ->
        collect(parent, results, Map.put(open, pid, Map.get(scenario, :name)))

      {:trace, pid, :return_from, {GlaPlus.Check, :run, _}, result} ->
        collect(parent, [{open[pid], result} | results], Map.delete(open, pid))

      :done ->
        send(parent, {:results, Enum.reverse(results)})
    end
  end

  defp numbered(results) do
    {results, _} =
      Enum.map_reduce(results, %{}, fn {name, r}, seen ->
        n = Map.get(seen, name, 0) + 1
        {{{name, n}, r}, Map.put(seen, name, n)}
      end)

    results
  end

  @doc "Prints the differences between two records; true if there are none."
  def compare(before, later) do
    [a, b] = for path <- [before, later], do: path |> File.read!() |> :erlang.binary_to_term()
    {ma, mb} = {Map.new(a), Map.new(b)}
    only = Enum.map(a, &elem(&1, 0)) -- Enum.map(b, &elem(&1, 0))
    new = Enum.map(b, &elem(&1, 0)) -- Enum.map(a, &elem(&1, 0))
    for k <- only, do: IO.puts("only before: #{inspect(k)}")
    for k <- new, do: IO.puts("only after: #{inspect(k)}")

    different =
      for {k, ra} <- a,
          rb = mb[k],
          fa = GlaPlus.Comparison.facts(ra),
          fb = GlaPlus.Comparison.facts(rb),
          fa !== fb do
        IO.puts("different: #{inspect(k)}")
        for {f, v} <- fa, v !== fb[f], do: IO.puts("  #{f}: #{short(v)}\n    now #{short(fb[f])}")
        k
      end

    kinds = a |> Enum.frequencies_by(&elem(&1, 1).kind) |> inspect()
    ms = fn m -> m |> Map.values() |> Enum.map(&(&1.stats[:tlc_ms] || 0)) |> Enum.sum() end

    IO.puts(
      "#{length(a)} checks #{kinds}, #{length(different)} different, " <>
        "#{length(only)} only before, #{length(new)} only after; " <>
        "TLC #{ms.(ma)} ms, now #{ms.(mb)} ms"
    )

    a != [] and only == [] and new == [] and different == []
  end

  defp short(v), do: inspect(v, limit: 30, printable_limit: 300)
end
