defmodule GlaPlus.Step145RepairLawsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws}
  alias GlaPlus.Laws.Distributed
  alias Fix.RepairLaws

  def reads(history), do: history

  test "versions are per client and key, and equal versions are allowed" do
    fun = {__MODULE__, :reads}
    history = [{:a, :x, 2}, {:a, :y, 1}, {:b, :x, 0}, {:a, :x, 2}]
    assert Distributed.monotonic_reads(history, fun)
    refute Distributed.monotonic_reads(history ++ [{:a, :x, 1}], fun)
    assert_raise ErlangError, fn -> Distributed.monotonic_reads([{:a, :x, nil}], fun) end
  end

  test "compare all observed ends and refuse incomplete comparisons" do
    left = %Check{kind: :pass, elixir_terminals: true, terminals: [:a, :b]}
    assert Laws.repair_equivalent?(left, %{left | terminals: [:b, :a]})
    refute Laws.repair_equivalent?(left, %{left | terminals: [:a]})

    for right <- [
          %{left | terminals: []},
          %{left | exhaustive: false},
          %{left | kind: :not_covered}
        ] do
      assert_raise ArgumentError, fn -> Laws.repair_equivalent?(left, right) end
    end
  end

  @tag :tlc
  @tag timeout: 240_000
  @tag :full
  test "repair_equivalent? tells two repairs with the same ends from a stale one" do
    scenarios =
      for mode <- [:snapshot, :journal, :stale] do
        %{
          name: "repair_laws_#{mode}_0",
          files: ["test/fixtures/repair_laws.ex"],
          clients: [replica: {RepairLaws, :repair, [mode]}],
          observe: {RepairLaws, :present},
          finally: []
        }
      end

    [snapshot, journal, stale] = Check.run_many(scenarios)
    for r <- [snapshot, journal, stale], do: assert(r.kind == :pass, Check.format(r))
    assert Laws.repair_equivalent?(snapshot, journal)
    refute Laws.repair_equivalent?(snapshot, stale)
  end

  defp replicas(name, mode, clients, laws, cover) do
    r =
      Check.run(%{
        name: "repair_laws_#{name}_#{mode}",
        files: ["test/fixtures/replicas.ex"],
        servers: [ra: {Fix.Replicas, mode}, rb: {Fix.Replicas, mode}],
        clients: clients,
        finally: laws,
        cover_finally: cover
      })

    IO.puts("#{name} #{mode}: #{r.kind}, #{r.stats[:distinct]} states")
    r
  end

  @tag :tlc
  @tag timeout: 300_000
  @tag :full
  test "anti-entropy brings a removed version back unless the removal is a tombstone" do
    law = Laws.no_resurrection({Fix.Replicas, :withdrawn}, {Fix.Replicas, :present})

    clients = [
      writer: {Fix.Replicas, :put_and_remove, [{:pid, :ra}, :k]},
      syncer: {Fix.Replicas, :sync, [{:pid, :ra}, {:pid, :rb}]}
    ]

    forget = replicas("resurrection", :forget, clients, [law], [{Fix.Replicas, :removed_some}])

    assert forget.kind == :counterexample and
             forget.property == "GlaPlus.Laws.Distributed.no_resurrection/3",
           Check.format(forget)

    tomb = replicas("resurrection", :tombstone, clients, [law], [{Fix.Replicas, :removed_some}])
    assert tomb.kind == :pass and tomb.exhaustive, Check.format(tomb)
  end

  @tag :tlc
  @tag timeout: 300_000
  test "a reader of two replicas reads an older version after a newer one unless it keeps its session" do
    law = Laws.monotonic_reads({Fix.Replicas, :reads})

    for how <- [:any, :session] do
      clients = [
        writer: {Fix.Replicas, :put_twice, [{:pid, :ra}, :k]},
        syncer: {Fix.Replicas, :push, [{:pid, :ra}, {:pid, :rb}]},
        reader: {Fix.Replicas, :reader, [{:pid, :ra}, {:pid, :rb}, :k, how]}
      ]

      r = replicas("reads_#{how}", :tombstone, clients, [law], [{Fix.Replicas, :read_newer}])

      if how == :any do
        assert r.kind == :counterexample and
                 r.property == "GlaPlus.Laws.Distributed.monotonic_reads/2",
               Check.format(r)
      else
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      end
    end
  end
end
