defmodule GlaPlus.Comparison do
  @moduledoc false

  # Shared by mix gla.compare and scripts/compare_checks.sh.
  # what a result says, without its times and paths
  def facts(r) do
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
      loop: Map.get(r, :loop),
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
end
