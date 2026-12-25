defmodule GlaPlus.Shorter do
  @moduledoc """
  Looks for an alternative, shorter violation of the same TLC invariant
  or deadlock in a random search. The original witness stays in place.
  The two violations may have different causes.
  """
  alias GlaPlus.{Check, TLC}

  @doc "Search the generated model as it stands, before its run directory is replaced."
  def run(%Check{kind: :counterexample, search: {:random, opts}, trace: trace, dir: dir}, timeout)
      when length(trace) > 1 and is_binary(dir) do
    with {:ok, raw} <- File.read(Path.join(dir, "MC.out")),
         {target, ^trace} <- Check.random_trace(raw),
         true <- target == :deadlock or match?({:invariant, _}, target) do
      dst = Path.join(dir, "shorter-#{System.unique_integer([:positive])}")
      File.mkdir!(dst)

      for file <- File.ls!(dir), file == "MC.cfg" or String.ends_with?(file, ".tla") do
        File.cp!(Path.join(dir, file), Path.join(dst, file))
      end

      deadline = System.monotonic_time(:millisecond) + min(15, timeout) * 1000
      search(dst, target, opts, length(trace), deadline)
    else
      _ -> {:error, "original trace unavailable"}
    end
  rescue
    e in File.Error -> {:error, Exception.message(e)}
  end

  def run(_, _), do: {:error, "requires a random counterexample of at least two steps"}

  # A missed witness at a given depth says nothing about shallower ones.
  # Vary the seed and depth, accepting only an actual shorter TLC trace.
  defp search(dir, target, opts, n, deadline) do
    depths = [n, div(n + 1, 2), n]
    attempts = Enum.with_index(depths, 1)

    Enum.reduce_while(attempts, {:error, "no shorter witness found"}, fn {depth, i}, none ->
      left = div(deadline - System.monotonic_time(:millisecond), 1000)
      search = [runs: opts[:runs], depth: depth, seed: rem(opts[:seed] + i, 2_147_483_648)]

      case left > 0 && TLC.run(dir, workers: 1, simulate: search, timeout: left) do
        {:finished, raw} ->
          case Check.random_trace(raw) do
            {^target, steps} when length(steps) > 0 and length(steps) < n ->
              {:halt, {:ok, %{dir: dir, trace: steps, search: search}}}

            _ ->
              {:cont, none}
          end

        _ ->
          {:halt, {:error, "shorter trace search timed out"}}
      end
    end)
  end

  def format(original, alternative) do
    opts = alternative.search

    trace =
      Enum.map_join(alternative.trace, "\n", fn s ->
        where = if s.loc in [nil, ""], do: "", else: " (#{s.loc})"
        "  #{s.n - 1} [#{s.proc}] #{s.text}#{where}"
      end)

    """
    Alternative counterexample for #{original.property} (#{length(alternative.trace)} steps, original #{length(original.trace)})
    TLC found this execution with seed #{opts[:seed]}, depth #{opts[:depth]}, up to #{opts[:runs]} runs and one worker.
    It may have a different cause.
    #{trace}
    Model and output in #{Path.relative_to_cwd(alternative.dir)}
    """
  end
end
