defmodule GlaPlus.DifferentialTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz.Differential, as: D

  @moduletag :full
  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 3_600_000

  defp size(key, default) do
    n = String.to_integer(System.get_env(key, to_string(default)))
    if n <= 0, do: raise("expected a positive #{key}")
    n
  end

  defp programs do
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED", "184"))
    D.programs(seed, size("GLA_FUZZ_DIFF", 1))
  end

  test "patterns, closures, binaries, selective receive and cleanup have exactly one end" do
    for p <- programs() do
      D.check(p, {:seq, D.sequential(p)}, [[]])
    end
  end

  test "every sampled racing end occurs in the exhaustive model" do
    trials = size("GLA_FUZZ_TRIALS", 12)

    for p <- programs() do
      D.check(p, {:race, D.race(p)}, D.delays(p, trials))
    end
  end

  test "the generated comparisons catch an inverted guard and a lost cast" do
    p = hd(programs())
    seq = D.sequential(p)
    compare = &D.compare({:seq, &1}, [[]], true)
    assert {:different, _, _} = mismatch = compare.(seq)

    # Exercise reduction on the actual planted mismatch.
    assert {[{0, 0, 0, 0}], _} = D.shrink(seq, mismatch, compare)

    {_, x, y, flag} = D.race(p)
    assert {:different, _, _} = D.compare({:race, {1, x, y, flag}}, D.delays(p, 3), true)
  end
end
