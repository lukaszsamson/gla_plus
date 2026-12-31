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

  # Every identifier of priv/tla without an underscore takes a process name
  # from all users, also the name of a parameter or a LET. These are the
  # ones it has; `own` was among them for a week and stopped scenarios
  # that had worked (docs/STEP41.md, "Upstream-tagged tests after the
  # review round").
  @reserved ~w(
    acc ack act action acts add added after alive all als ans apart arg args arity
    armed asked async attempt bad base before behind bit bits body born both bs cancel
    cap caps changed clashes class closed closer conns cont content cs ctx ctx0 cup
    cur custom data dd dead decided default deliveries delta dest dflt dials died div
    done down downs drop dropped ds dyn e1 earlier en enc ended enter entry ents env
    err es ev ex exitOf exits extra f0 far fill first flag fr frame free from front
    full fwd g1 g2 g3 g4 g5 g6 go gone group half halt halves hasmsg heap here hi
    hidden hit hits hp id idle ids in inA inB incr inherit init ins interested
    internal isUp it item items job ka kb keep kept kept0 key keys kind known ks kv
    last lasts lastsN late leading least left len lifecycle limit line little live lk
    ln lo loc locks lose lost lst lst0 m0 marked maybe mb mb0 mb1 mbox members method
    mfa mine mineGl mod mode mon mons more moved moves ms msg mt nack name names neg
    new news next nexts nm nn noExit none notify notin nx o0 obj objs off ok old
    ondown one op ops opt opts os other others out over pad parts past pat pc peers
    pending pgNet pick picked pid pids pos post1 posted prior ps pset pushed quiet
    reach ready reason ref refc reg replies reps req res rest restq restq0 restq1
    result rg rgk rk row rows rp runs rv sa sb scope scopes second seen segment self
    sent seq seqs set shift signals signed site sites size sizes sm srck st stale
    state status step stk stop strip sub subseteq sum sure sys sys0 sysA sysA0 sysB t0
    ta tab tabs tag taken tb text tid time tm tmo to todo told top trapping ts type
    types unit up upd ups val vals value vars via view visible vs was watchers what
    who why win wires zero zs
  )

  test "the TLA+ takes no more names from the users than these" do
    now = Scenario.reserved()

    assert now -- @reserved == [],
           "new identifiers in priv/tla (or @written in lib/gla_plus/scenario.ex) take these " <>
             "process names from every user: #{Enum.join(now -- @reserved, ", ")}. " <>
             "Give them the prefix gla_ (gla_own, not own); do not add them to the list here."

    assert @reserved -- now == [],
           "no longer reserved, so take them out of the list here, or they can be " <>
             "taken again unseen: #{Enum.join(@reserved -- now, ", ")}"
  end

  test "words that the TLA+ had taken are process names" do
    for name <- ~w(own owned held made now depth back gifts heads needed erases expr)a do
      assert %Scenario{} =
               Scenario.new(%{name: "free", clients: [{name, {Fix.Diagnosis, :done, []}}]})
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
