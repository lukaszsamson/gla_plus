defmodule GlaPlus.Step133WriteLawsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws}
  alias GlaPlus.Laws.Distributed

  @entries {Fix.WriteLaws, :entries}
  @requested {Fix.WriteLaws, :requested}
  @confirmed {Fix.WriteLaws, :confirmed}

  def entries(view), do: view.entries
  def requests(view), do: view.requests

  test "retries, missing writes and stale tokens" do
    effects = {__MODULE__, :entries}
    requests = {__MODULE__, :requests}
    v = %{entries: [:a, :a], requests: [:a, :b, :a]}
    assert Distributed.at_most_once(v, effects, requests)
    refute Distributed.at_most_once_per_request(v, effects, requests)
    refute Distributed.at_most_once_per_request(%{v | entries: [:other]}, effects, requests)
    assert Distributed.at_most_once_per_request(%{v | entries: [:a]}, effects, requests)
    refute Distributed.acknowledged_writes_survive(v, requests, effects)
    assert Distributed.acknowledged_writes_survive(%{v | entries: [:b, :a]}, requests, effects)
    assert Distributed.fenced_writes(%{entries: [{1, 1}, {3, 2}]}, effects)
    refute Distributed.fenced_writes(%{entries: [{1, 2}]}, effects)

    assert_raise ErlangError, ~r/bad_fenced_write/, fn ->
      Distributed.fenced_writes(%{entries: [{:old, 1}]}, effects)
    end
  end

  @tag :tlc
  @tag timeout: 300_000
  test "the translated laws distinguish a duplicate, a lost write and a stale writer" do
    once = Laws.at_most_once_per_request(@entries, @requested)
    kept = Laws.acknowledged_writes_survive(@confirmed, @entries)
    fenced = Laws.fenced_writes(@entries)

    for {name, entries, invariants, final, property} <- [
          {"ok", [:a, :b], [once], [kept], nil},
          {"duplicate", [:a, :a], [once], [], "at_most_once_per_request/3"},
          {"missing", [:a, :b], [], [kept], "acknowledged_writes_survive/3"},
          {"old", [{1, 1}, {1, 2}], [fenced], [], "fenced_writes/2"},
          {"new", [{1, 1}, {2, 2}], [fenced], [], nil}
        ] do
      r =
        Check.run(%{
          name: "write_law_#{name}",
          files: ["test/fixtures/write_laws.ex"],
          servers: [ledger: {Fix.WriteLaws, if(name == "missing", do: :lose, else: :keep)}],
          clients: [writer: {Fix.WriteLaws, :write, [{:pid, :ledger}, entries]}],
          invariants: invariants,
          finally: final
        })

      if property do
        assert r.kind == :counterexample and r.property == "GlaPlus.Laws.Distributed." <> property,
               Check.format(r)
      else
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      end
    end
  end

  @tag :tlc
  test "an acknowledgement on the surviving node outlives the original server" do
    law = Laws.acknowledged_writes_survive(@confirmed, {Fix.WriteLaws, :recovered})

    for ids <- [[], [:a]] do
      r =
        Check.run(%{
          name: "write_law_recovered_#{length(ids)}",
          files: ["test/fixtures/write_laws.ex"],
          nodes: [left: [:writer], right: [:original]],
          clients: [
            writer: {Fix.WriteLaws, :restart, [{:pid, :original}]},
            original: {Fix.WriteLaws, :before_restart, []}
          ],
          restart: [right: [recovered: {Fix.WriteLaws, :recover, [ids]}]],
          finally: [law]
        })

      if ids == [] do
        assert r.kind == :counterexample and
                 r.property == "GlaPlus.Laws.Distributed.acknowledged_writes_survive/3",
               Check.format(r)
      else
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      end
    end
  end
end
