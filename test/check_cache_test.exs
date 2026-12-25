defmodule GlaPlus.CheckCacheTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, CheckCache, Scenario}

  @moduletag :full
  @moduletag :tlc
  @moduletag :tmp_dir

  test "a hit restores the TLC output into a fresh run and still reports the observations" do
    s = Scenario.load("examples/counter/repaired.exs")
    s = %{s | name: "cached_#{System.pid()}_#{System.unique_integer([:positive])}"}
    before = Check.run(s, cache: true)
    assert before.kind == :pass and before.exhaustive
    refute before.stats[:cache_hit]
    raw = File.read!(Path.join(before.dir, "MC.out"))

    hit = Check.run(s, cache: true)
    assert hit.dir != before.dir
    assert hit.stats.cache_hit and hit.stats.tlc_runs == []
    assert hit.stats.distinct == before.stats.distinct
    assert hit.kind == :pass and hit.exhaustive
    assert hit.terminals == before.terminals
    assert Check.format(hit) =~ "cache hit"
    assert File.read!(Path.join(hit.dir, "MC.out")) == raw

    fresh = Check.run(s)
    refute fresh.stats[:cache_hit]
    assert [{"MC", _}] = fresh.stats.tlc_runs
  end

  test "generated files, inputs, workers and bounds contribute to the key", %{tmp_dir: dir} do
    s = Scenario.load("examples/counter/repaired.exs")
    key = CheckCache.key(dir, s)
    refute CheckCache.key(dir, %{s | workers: 2}) == key
    refute CheckCache.key(dir, %{s | files: []}) == key
    refute CheckCache.key(dir, put_in(s.bounds.max_int, 3)) == key

    for name <- ~w(GlaCode.tla MC.cfg GlaKernel.tla Helper.tla) do
      path = Path.join(dir, name)
      File.write!(path, "first")
      first = CheckCache.key(dir, s)
      File.write!(path, "second")
      refute first == CheckCache.key(dir, s)
      File.rm!(path)
    end
  end

  test "inherited JVM options contribute to the key", %{tmp_dir: dir} do
    s = Scenario.load("examples/counter/repaired.exs")
    key = CheckCache.key(dir, s)

    for var <- ~w(JAVA_TOOL_OPTIONS JDK_JAVA_OPTIONS _JAVA_OPTIONS) do
      previous = System.get_env(var)
      System.put_env(var, "-Dgla.cache.test=true")

      try do
        refute CheckCache.key(dir, s) == key
      after
        if previous, do: System.put_env(var, previous), else: System.delete_env(var)
      end
    end
  end

  test "a slot collision never supplies another pass and an incomplete run never fills it" do
    key = :crypto.strong_rand_bytes(32)
    <<slot, rest::binary>> = key
    other = <<rem(slot + 64, 256), rest::binary>>
    pass = %Check{kind: :pass, stats: %{tlc_runs: [{"MC", 1}]}}
    CheckCache.store(key, pass, "previous output")
    assert CheckCache.fetch(key) == {:ok, "previous output"}
    assert CheckCache.fetch(other) == :miss

    for r <- [
          %{pass | kind: :counterexample},
          %{pass | exhaustive: false},
          %{pass | kind: :inconclusive}
        ] do
      CheckCache.store(other, r, "wrong")
      assert CheckCache.fetch(other) == :miss
    end
  end
end
