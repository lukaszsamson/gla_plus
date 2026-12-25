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

  defp programs(count \\ 7) do
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED", "184"))
    D.programs(seed, size("GLA_FUZZ_DIFF", count))
  end

  test "patterns, closures, binaries, selective receive and cleanup have exactly one end" do
    for p <- programs() do
      D.check(p, {:seq, D.sequential(p)}, [[]])
    end
  end

  test "racing ends agree in both directions except for an optional call timeout" do
    trials = size("GLA_FUZZ_TRIALS", 12)

    for p <- programs(10), race <- D.races(p) do
      D.check(p, {:race, race}, D.delays(p, trials))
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
    race = {1, x, y, flag}

    assert {:different, {_, obs}, _} =
             lost = D.compare({:race, race}, D.delays(%{p | kind: 1}, 3), true)

    assert {_, {:different, {_, ^obs}, _}} =
             D.shrink_race(race, lost, &D.compare({:race, &1}, [&2], true))
  end

  test "a kernel that adds a bogus DOWN reason fails the reverse comparison" do
    p = %{hd(programs()) | kind: 2}

    change =
      {~s|Append(@, DownMsg(m.ref, m.obj, TAtom("normal")))|,
       ~s|Append(@, DownMsg(m.ref, m.obj, TAtom("noproc")))|}

    GlaPlus.Fuzz.Race.with_kernel(change, fn ->
      assert {:extra, _, [{:ok, :normal}]} = D.compare({:race, D.race(p)}, D.delays(p, 3))
    end)
  end

  test "unlink prevents an EXIT even when the child is ready to exit" do
    unlink = ~s|[] op = "unlink" ->|
    change = {unlink <> " SysOk(True, sys, mb) [] FALSE ->", unlink}
    program = {:race, {:unlink, 1, 2, false}}

    GlaPlus.Fuzz.Race.with_kernel(change, fn ->
      assert {:different, {_, {:ok, :none}}, _} = D.compare(program, [[0, 0]])
    end)
  end

  test "forced shuffles find a missing BEAM end after covering all model ends" do
    program = {:race, {{:ets, [:insert], [:insert]}, 1, 2, false}}
    schedules = [order: [:a, :a, :b, :b], order: [:a, :b, :a, :b]]

    assert {:different, {{:order, _}, {:ok, {[key: 4], [key: 4]}}}, ends} =
             D.compare(program, schedules, true)

    assert Enum.sort(ends) == [{:ok, {[key: 2], [key: 2]}}, {:ok, {[key: 2], [key: 4]}}]
  end

  test "one sampled ETS order needs other interleavings to recover other ends" do
    race = {{:ets, [:delete, :insert], [:insert_new, :insert]}, 1, 2, false}
    assert D.compare({:race, race}, [{:order, [:a, :a, :a, :b, :b, :b]}]) == :same
  end

  test "shrinking a race keeps the exact sampled result, even if a different bug appears" do
    original = {{:ets, [:delete, :insert], [:insert_new]}, 0, 0, false}
    lost = {:different, {[0, 4], {:ok, :missing}}, [:other]}

    compare = fn {{:ets, worker, _}, _, _, _}, [0, 4] ->
      if :delete in worker, do: lost, else: {:different, {[0, 4], {:ok, :other}}, []}
    end

    assert {{{:ets, [:delete], []}, 0, 0, false}, ^lost} = D.shrink_race(original, lost, compare)
    assert {^original, ^lost} = D.shrink_race(original, lost, fn _, _ -> :same end)
  end
end
