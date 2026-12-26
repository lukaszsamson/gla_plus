defmodule GlaPlus.ProcessNamesTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Diagnosis, Scenario}
  alias Fix.Laws.{Client, Counter, Props}

  @moduletag :tlc

  test "parameters of the hand-written TLA+ are still reserved" do
    for name <- [:limit, :msg, :old, :val, :ans] do
      assert_raise ArgumentError, ~r/is a name the model's own TLA\+ uses/, fn ->
        Scenario.new(%{name: "reserved", clients: [{name, {Fix.Diagnosis, :done, []}}]})
      end
    end
  end

  @tag :full
  test "a supervisor check allows processes named after its former locals" do
    names = [:period, :times, :specs, :permanent]

    r =
      Check.run(%{
        name: "supervision_names",
        files: ["test/fixtures/diagnosis.ex"],
        clients: for(name <- names, do: {name, {Fix.Diagnosis, :done, []}}),
        checks: [:restart_intensity]
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end

  @tag :full
  test "the view and a refinement allow processes named ix and safe" do
    r =
      Check.run(%{
        name: "refinement_names",
        files: ["test/fixtures/laws.ex"],
        servers: [counter: {Counter, 0}],
        clients: [
          ix: {Client, :increment_atomically, [{:pid, :counter}]},
          safe: {Client, :increment_atomically, [{:pid, :counter}]}
        ],
        refines: [
          {"test/fixtures/abstract_counter_by_hand.tla",
           variables: %{cnt: {Props, :count}}, constants: %{max: 2}}
        ]
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end

  @tag :full
  test "comparing orders of calls with clients named idx, remaining and same" do
    s =
      Scenario.new(%{
        name: "diagnosis_call_names",
        files: ["test/fixtures/diagnosis.ex"],
        servers: [srv: {Fix.Diagnosis, %{count: 0}}],
        clients: [
          remaining: {Fix.Diagnosis, :add, [{:pid, :srv}, 1]},
          same: {Fix.Diagnosis, :add, [{:pid, :srv}, 2]},
          idx: {Fix.Diagnosis, :done, []}
        ],
        finally: [{Fix.Diagnosis, :counted, [3]}]
      })

    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    assert {:ok, report} = Diagnosis.run(r, s)
    assert List.last(report.values) == "3"
  end

  @tag :full
  test "comparing arrivals from a process named idx" do
    s =
      Scenario.new(%{
        name: "diagnosis_arrival_names",
        files: ["test/fixtures/diagnosis.ex"],
        clients: [
          idx: {Fix.Diagnosis, :post, [{:pid, :reader}, :first]},
          bob: {Fix.Diagnosis, :post, [{:pid, :reader}, :second]},
          reader: {Fix.Diagnosis, :take, []}
        ],
        finally: [{Fix.Diagnosis, :in_order}]
      })

    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    assert {:ok, report} = Diagnosis.run(r, s)
    assert report.passing == Enum.reverse(report.original)
  end
end
