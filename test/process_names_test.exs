defmodule GlaPlus.ProcessNamesTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Diagnosis, Laws, Scenario, TlaNames}
  alias Fix.Laws.{Client, Counter, Props}

  @moduletag :tlc

  test "parameters and variables of the hand-written TLA+ are still reserved" do
    for name <- [:limit, :msg, :old, :val, :ans, :last] do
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
    ack act action acts add added after all als ans apart arg args armed asked
    async attempt bad base before behind born both bs cancel changed clashes class
    closed closer conns cont content ctx ctx0 custom data dead decided default
    deliveries dest dials died done down downs drop dropped ds dyn e1 earlier
    ended enter entry ents env ev ex exitOf exits extra f0 far fr frame free
    from front full g1 g2 g3 g4 g5 g6 go gone half halt halves heap here hi
    hidden hit hits hp id idle ids in inA inB inherit init ins interested internal
    isUp keep kept kept0 key keys kind known ks last lasts lastsN late left
    lifecycle limit line live lk lo loc locks lose lost lst lst0 m0 marked maybe
    mb mb0 mb1 mbox members method mine mineGl mode mon mons more moved moves ms
    msg nack name names new news next nexts nm noExit notify nx o0 obj objs ok old
    ondown one op ops opts other others out over pc peers pending pgNet picked pid
    pids pos post1 posted prior ps pset pushed quiet reach ready reason ref refc
    reg replies reps req res rest restq restq0 restq1 result row rows rp runs
    scope scopes second seen segment self sent seq set signals site sites size sm
    srck st stale status step stk strip sub sure sys sys0 sysA sysA0 sysB t0
    ta tab tabs tag taken text time tm tmo to todo told top trapping type types up
    upd ups val value vars via view visible was watchers what who why win wires
    zero zs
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

  # A name that only text in lib/ has is not among the reserved ones, which are
  # read from priv/tla: a process of that name would be defined twice.
  test "no TLA+ written in lib/ has a name that a process can have" do
    found =
      for path <- Path.wildcard("lib/**/*.ex"),
          {line, text} <- TlaNames.written(File.read!(path)),
          name <- TlaNames.free(text),
          do: {name, "#{path}:#{line}"}

    assert found == [], "give these the prefix gla_ (gla_own, not own): #{inspect(found)}"
  end

  test "the scan of lib/ finds a name in a definition, a LET, a quantifier and a parameter" do
    source = ~S'''
    @doc "LET undoc == 1 IN undoc"
    def text(x), do: "LET binder == s.field IN \\E quantified \\in #{x} : binder"
    def more, do: """
      GlaOp(param) == [field |-> "text", other \\in {1} |-> param] \\* remark
      """
    def raw, do: ~S"LAMBDA lambda : lambda"
    def prose, do: "a let and a binder"
    '''

    names = for {_line, text} <- TlaNames.written(source), name <- TlaNames.names(text), do: name
    assert Enum.sort(names -- ["in", "in"]) == ~w(binder lambda other param quantified)
  end

  # The text as it is generated, with every check by name and every law: the
  # names that the compiler puts together are in it too.
  describe "the generated modules have no name that a process can have:" do
    @f {Fix.LawNames, :f}
    @base %{
      files: ["test/fixtures/law_names.ex"],
      servers: [alice: {Fix.LawNames, 0}],
      clients: [bob: {Fix.LawNames, :run, []}],
      keep_alive: [:bob],
      clock: :quiet
    }

    test "every check by name" do
      generated("checks", checks: Scenario.checks())
      generated("checks_any", checks: Scenario.checks() -- [:one_outcome], search: {:random, []})
    end

    test "every law, as an entry of each kind" do
      instances = [left: :alice, right: :bob]

      always = [
        Laws.converges(@f, instances),
        Laws.at_most_one(@f, instances),
        Laws.exactly_one(@f, instances),
        Laws.ends_linked([:left, :right]),
        Laws.live_owner_kept(@f, @f, instances),
        Laws.holders_alive(@f, instances),
        Laws.agreed_owner(@f, [:alice], instances),
        Laws.at_most_once(@f, @f),
        Laws.at_most_once_per_request(@f, @f),
        Laws.exclusive_execution(@f),
        Laws.bounded_concurrency(@f, 1),
        Laws.waiters_released(@f, @f),
        Laws.resources_released(),
        Laws.no_orphan_workers(@f, instances),
        Laws.membership_consistent(@f, @f, instances),
        Laws.no_stale_routing(@f),
        Laws.requests_accounted_for(@f, @f),
        Laws.result_in(:bob, [:running]),
        Laws.live_workers(0..2),
        Laws.cleanup_on_return(:bob, [:monitors, :timers]),
        Laws.quiescent_mailboxes([:bob]),
        Laws.acknowledged_writes_survive(@f, @f),
        Laws.no_resurrection(@f, @f),
        Laws.monotonic_reads(@f),
        Laws.demand_respected(@f),
        Laws.no_events_after_cancel(@f),
        Laws.delivery_accounted_for(@f, @f, @f),
        Laws.read_your_writes(@f),
        Laws.causal_delivery(@f),
        Laws.eventually_recovered(@f, 1),
        Laws.linearizable(@f, 0, @f),
        Laws.clean_handoff(@f, @f, @f),
        Laws.fenced_writes(@f),
        Laws.fenced_in_order(@f),
        Laws.answered_agrees(@f, @f, [:bob])
      ]

      covers = [
        workers: Laws.covers_workers(@f, instances),
        membership: Laws.covers_membership(@f, @f, instances),
        operation: Laws.covers_operation(:any),
        unanswered: Laws.covers_unanswered(@f, @f, [:bob], @f),
        partition: Laws.covers_partition(:left, :right),
        node_down: Laws.covers_node_down(:left),
        resources: Laws.resources_in_use(:bob, [:monitors])
      ]

      # (a law that is added has to be added here)
      other = %{
        released: :resources_released,
        routed: :no_stale_routing,
        completed: :covers_operation
      }

      given = for {_, law, _} <- always ++ Keyword.values(covers), do: Map.get(other, law, law)
      no_entries = ~w(run check! repair_equivalent? owners partition_heals answered)a
      all = Enum.uniq(Keyword.keys(Laws.__info__(:functions)))
      assert Enum.sort(given) == Enum.sort(all -- no_entries)

      nodes = [left: [:alice], right: [:bob]]
      at_end = Enum.reject(always, &match?({_, :bounded_concurrency, _}, &1))

      generated("laws_always", nodes: nodes, invariants: always, cover: covers)
      generated("laws_at_end", nodes: nodes, finally: at_end, cover_finally: covers)

      generated("laws_in_time",
        leads_to: Laws.answered(alice: [:bob]),
        eventually: [@f],
        observe: @f,
        async_signals: :all
      )
    end

    defp generated(name, more) do
      dir = Check.prepare!(Map.merge(@base, Map.new([name: "names_#{name}"] ++ more)))

      text =
        Path.wildcard(Path.join(dir, "*.tla"))
        |> Enum.reject(&File.exists?(Path.join("priv/tla", Path.basename(&1))))
        |> Enum.map_join("\n", &File.read!/1)

      assert "pc" in TlaNames.names(text)
      assert TlaNames.free(text) -- ~w(alice bob) == []
    end
  end

  # A supervisor's children were `cs` in the text of this check.
  @tag :full
  test "the check of a DynamicSupervisor's children allows a client named cs" do
    r =
      Check.run(
        Map.merge(@base, %{
          name: "children_names",
          clients: [cs: {Fix.LawNames, :run, []}],
          keep_alive: [],
          checks: [:permanent_children_alive]
        })
      )

    assert r.kind == :pass, Check.format(r)
  end

  # Every one must resolve as a process constant in a user property.
  # Stop at the first return, before enumerating orders of the clients.
  @tag :full
  @tag :tmp_dir
  test "process names freed from library locals and TLA+ operators", %{tmp_dir: dir} do
    names = ~w(
      acc alive arity bit bits body cap caps cs cup cur dd dflt div en enc err es
      fill first flag fwd group hasmsg incr it item items job ka kb kv leading least len little ln
      mfa mod mt neg nn none notin off opt os pad parts past pat pick rg rgk rk rv
      sa sb seqs shift signed sizes state stop subseteq sum tb tid ts unit vals vs
    )a

    props = Path.join(dir, "client_names.tla")

    File.write!(props, """
    --------------------------- MODULE client_names -----------------------------
    EXTENDS GlaKernel
    NoClientDone == Clients = {#{Enum.join(names, ", ")}} => \\A c \\in Clients : ~Done(c)
    =============================================================================
    """)

    r =
      Check.run(%{
        name: "client_names",
        timeout: 15,
        files: ["test/fixtures/diagnosis.ex"],
        clients: for(name <- names, do: {name, {Fix.Diagnosis, :done, []}}),
        props: props,
        invariants: ["NoClientDone"]
      })

    assert r.kind == :counterexample and r.property == "NoClientDone", Check.format(r)
  end

  @tag :full
  test "a machine named state still dispatches state functions" do
    r =
      Check.run(%{
        name: "state_name",
        files: ["test/fixtures/statem.ex"],
        statems: [state: {Fix.Door, 42}],
        clients: [first: {Fix.StatemClient, :unlock, [{:pid, :state}]}],
        observe: {GlaPlus.ModelCase, :results}
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert [%{state: :running, first: {:ok, :ok}}] = r.terminals
  end

  @tag :full
  test "a registered name, a pid and a result keep their spelling" do
    r =
      Check.run(%{
        name: "item_names",
        files: ["test/fixtures/laws.ex"],
        servers: [items: {Fix.Laws.Quiet, :item}],
        registered: [:items],
        clients: [
          item: {Fix.Laws.Quiet, :talk, [:items, :read]},
          it: {Fix.Laws.Quiet, :talk, [{:pid, :items}, :read]}
        ],
        observe: {GlaPlus.ModelCase, :results}
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert [%{items: :running, item: {:ok, :item}, it: {:ok, :item}}] = r.terminals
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
