defmodule GlaPlus.CheckRecorder do
  @moduledoc """
  An ExUnit formatter that writes down the result of every
  `GlaPlus.Check.run/1` of a test run, and the comparison of two such
  records. For a change that must not change any result (the kernel's text,
  how TLC is run): scripts/compare_checks.sh runs the same tests in two
  checkouts and compares.

  The record is a file of Erlang terms, GLA_CHECKS: `{{scenario name, n},
  result}`, the n-th check of that name.
  """
  use GenServer

  @impl true
  def init(_opts) do
    # (a tracer of its own, which must not be a process that is traced)
    me = self()
    tracer = spawn_link(fn -> collect(me, []) end)
    :erlang.trace(:all, true, [:call, {:tracer, tracer}])
    # (a pattern for a module that is not loaded matches nothing)
    Code.ensure_loaded!(GlaPlus.Check)
    1 = :erlang.trace_pattern({GlaPlus.Check, :run, 1}, [{:_, [], [{:return_trace}]}], [:local])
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
      {:results, results} ->
        File.write!(System.fetch_env!("GLA_CHECKS"), :erlang.term_to_binary(numbered(results)))
    end

    {:noreply, tracer}
  end

  def handle_cast(_event, tracer), do: {:noreply, tracer}

  # (Check.run/1 calls nothing of itself: one call open for each process)
  defp collect(parent, results, open \\ %{}) do
    receive do
      {:trace, pid, :call, {_, :run, [scenario]}} ->
        collect(parent, results, Map.put(open, pid, Map.get(scenario, :name)))

      {:trace, pid, :return_from, {_, :run, 1}, result} ->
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
      for {k, ra} <- a, rb = mb[k], fa = facts(ra), fb = facts(rb), fa != fb do
        IO.puts("different: #{inspect(k)}")
        for {f, v} <- fa, v != fb[f], do: IO.puts("  #{f}: #{short(v)}\n    now #{short(fb[f])}")
        k
      end

    kinds = a |> Enum.frequencies_by(&elem(&1, 1).kind) |> inspect()
    ms = fn m -> m |> Map.values() |> Enum.map(&(&1.stats[:tlc_ms] || 0)) |> Enum.sum() end

    IO.puts(
      "#{length(a)} checks #{kinds}, #{length(different)} different; TLC #{ms.(ma)} ms, now #{ms.(mb)} ms"
    )

    only == [] and new == [] and different == []
  end

  # what a result says, without its times and paths
  defp facts(r) do
    # (a random search goes on while the trace of what it found is printed)
    stopped = r.search != :exhaustive and r.kind != :no_violation_found

    %{
      kind: r.kind,
      property: r.property,
      violated: r.violated,
      reason: r.reason,
      exhaustive: r.exhaustive,
      limits: r.limits,
      terminals: r.terminals && Enum.sort(r.terminals),
      terminals_reason: r.terminals_reason,
      cover: r.cover,
      trace_length: length(r.trace || []),
      trace: r.trace,
      states: r.states && :erlang.binary_to_term(r.states),
      runs: for({config, _ms} <- r.stats[:tlc_runs] || [], do: config),
      stats: r.stats |> untimed() |> Map.drop(if stopped, do: [:checked], else: [])
    }
  end

  # (node_steps_first and node_steps_far are the stats of a run before)
  defp untimed(stats) do
    for {k, v} <- stats,
        k not in [:translate_ms, :tlc_ms, :tlc_runs, :code_bytes],
        into: %{},
        do: {k, if(is_map(v), do: untimed(v), else: v)}
  end

  defp short(v), do: inspect(v, limit: 30, printable_limit: 300)
end
