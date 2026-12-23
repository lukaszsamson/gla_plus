defmodule GlaPlus.Step121LawsTest do
  @moduledoc """
  Step 121: three laws more in `GlaPlus.Laws`, and a predicate for
  `cover:`.

    * `agreed_owner/4`: every instance names the same owner, a living
      process, one of those that may own. On two registries
      (`Fix.DistLaws.Names`): it passes where one client registers and
      lives; it has a counterexample where the client has ended (both
      registries name it: `converges/3` passes) and where two clients
      register on a registry each (each registry names one:
      `exactly_one/3` asked of each registry passes).
    * `at_most_once/2`: what is counted is not more than was asked for.
      On `examples/retry` it gives what the invariant written there by
      hand gives: a counterexample for the payer that asks again
      without a request id, a pass with one. The same on
      `Fix.RemoteCall` (a caller that asks again after nodedown, and
      one that does not) and for a call that times out, on one node.
    * `answered_agrees/3`: an answer agrees with the server's state, and
      a caller without an answer is held to nothing. It passes for a
      caller that returns the nodedown as it is, with
      `covers_unanswered/4` saying that the counter was seen at 0 and
      at 1 behind a nodedown; it has a counterexample for a caller that
      takes nodedown for "not counted". It passes for the caller that
      asks again: that one is `at_most_once/2`'s.
    * A law that is not one, a wrong number of arguments, an option
      that is not one, and a process the scenario does not have are
      errors when the scenario is made.

  Every check is exhaustive within its bounds (the default ones:
  mailboxes of 4, 3 processes started during a run; one call timeout
  where a call has a time). docs/STEP41.md, "Step 121", has the numbers.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, Scenario}
  alias GlaPlus.Laws.Distributed, as: D

  @moduletag :capture_log
  @moduletag timeout: 1_800_000

  @fix Fix.Laws121
  @law "GlaPlus.Laws.Distributed."
  @files [
    "test/fixtures/dist_laws.ex",
    "test/fixtures/remote_call.ex",
    "test/fixtures/laws121.ex"
  ]

  defp report(name, r) do
    if System.get_env("GLA_STEP121_PRINT") do
      IO.puts("\n== #{name}: #{r.kind} #{inspect(r.property)} #{inspect(r.stats)}")
      if r.kind != :pass, do: IO.puts(Check.format(r))
    end

    r
  end

  defp run(scenario), do: report(scenario.name, Check.run(scenario))

  defp passes(r), do: assert(r.kind == :pass and r.exhaustive, Check.format(r))

  defp fails(r, law),
    do: assert({r.kind, r.property} == {:counterexample, @law <> law}, Check.format(r))

  ## the scenarios

  # two registries, a client on the left that registers :key; `more`
  # may add a client on the right that does the same
  defp registries(name, more) do
    Map.merge(
      %{
        name: "laws121_" <> name,
        files: @files,
        nodes: [left: [:na, :ca], right: [:nb]],
        servers: [
          na: {Fix.DistLaws.Names, {:careful, {:pid, :nb}}},
          nb: {Fix.DistLaws.Names, {:careful, {:pid, :na}}}
        ],
        clients: [ca: {Fix.DistLaws, :register, [{:pid, :na}, :key]}],
        keep_alive: [:ca]
      },
      Map.new(more)
    )
  end

  @both [left: :na, right: :nb]
  defp agreed(among \\ [:ca, :cb], opts \\ []),
    do: Laws.agreed_owner({@fix, :owner}, among, @both, [key: :key] ++ opts)

  # a counter on the right, a caller on the left, and a process of the
  # caller's node that takes the link away at any moment
  defp counter(name, caller, more) do
    Map.merge(
      %{
        name: "laws121_" <> name,
        files: @files,
        nodes: [left: [:alice, :carol], right: [:counter]],
        servers: [counter: {Fix.RemoteCall.Counter, 0}],
        clients: [
          alice: caller,
          carol: {Fix.RemoteCall, :cuts, [{:pid, :counter}]}
        ]
      },
      Map.new(more)
    )
  end

  @once Laws.at_most_once({Fix.Laws121, :counted}, 1)
  @answered Laws.answered_agrees({Fix.Laws121, :outcome}, {Fix.Laws121, :agrees?}, [:alice])

  describe "the entries" do
    test "are the functions of the view with what they are given" do
      assert agreed() ==
               {D, :agreed_owner, [{@fix, :owner}, {:key, :key}, [:ca, :cb], @both, :linked]}

      assert {D, :agreed_owner, [{@fix, :key_owner}, :no_key, :any, @both, :always]} =
               Laws.agreed_owner({@fix, :key_owner}, :any, @both, when: :always)

      assert @once == {D, :at_most_once, [{@fix, :counted}, 1]}

      assert Laws.at_most_once({@fix, :counted}, {@fix, :asked}) ==
               {D, :at_most_once, [{@fix, :counted}, {@fix, :asked}]}

      assert @answered ==
               {D, :answered_agrees, [{@fix, :outcome}, {@fix, :agrees?}, [:alice]]}

      assert Laws.covers_unanswered({@fix, :outcome}, {@fix, :agrees?}, [:alice], :not_counted) ==
               {D, :covers_unanswered,
                [{@fix, :outcome}, {@fix, :agrees?}, [:alice], :not_counted]}
    end

    # (by apply: the type checker sees a bad argument too)
    test "an option that is not one, and an argument of the wrong kind, are refused" do
      e =
        assert_raise ArgumentError, fn ->
          Laws.agreed_owner({@fix, :owner}, [:ca], @both, kye: :key)
        end

      assert e.message =~ "unknown options [:kye]" and e.message =~ "[:when, :key]"

      e =
        assert_raise ArgumentError, fn ->
          Laws.exactly_one({@fix, :named?}, @both, wen: :always)
        end

      assert e.message =~ "unknown options [:wen]"

      for {fun, args, pattern} <- [
            {:agreed_owner, [{@fix, :owner}, [:ca], @both, [when: :sometimes]], "when: is"},
            {:agreed_owner, [{@fix, :owner}, [:ca], @both, :always], "keyword list"},
            {:agreed_owner, [{@fix, :owner}, :ca, @both], "by name"},
            {:agreed_owner, [{@fix, :owner}, [], @both], "by name"},
            {:agreed_owner, [:owner, [:ca], @both], "{Module, :function}"},
            {:agreed_owner, [{@fix, :owner}, [:ca], []], "instances"},
            {:at_most_once, [{@fix, :counted}, -1], "the requests are"},
            {:at_most_once, [{@fix, :counted}, :one], "the requests are"},
            {:at_most_once, [:counted, 1], "{Module, :function}"},
            {:answered_agrees, [{@fix, :outcome}, {@fix, :agrees?}, :alice], "the callers"},
            {:answered_agrees, [{@fix, :outcome}, {@fix, :agrees?}, []], "the callers"},
            {:answered_agrees, [{@fix, :outcome}, :agrees?, [:alice]], "{Module, :function}"},
            {:covers_unanswered, [{@fix, :outcome}, {@fix, :agrees?}, :alice, 1], "the callers"}
          ] do
        e = assert_raise ArgumentError, fn -> apply(Laws, fun, args) end
        assert e.message =~ pattern, e.message
      end
    end
  end

  describe "names are the scenario's" do
    defp refused(scenario, pattern) do
      e = assert_raise ArgumentError, fn -> Scenario.new(scenario) end
      assert e.message =~ "GlaPlus.Laws", e.message
      assert e.message =~ pattern, e.message
      e.message
    end

    test "a law that is not one, written as the tuple" do
      law = {D, :agred_owner, [{@fix, :owner}, {:key, :key}, [:ca], @both, :linked]}
      msg = refused(registries("typo", finally: [law]), ":agred_owner is not a law")
      assert msg =~ ":agreed_owner" and msg =~ ":at_most_once"

      # ... in every place an entry can be
      for key <- [:invariants, :cover, :cover_finally] do
        refused(
          registries("typo", [{key, [{D, :at_most_onse, [{@fix, :counted}, 1]}]}]),
          "not a law"
        )
      end

      refused(registries("typo", observe: {D, :owner, [{@fix, :owner}, @both]}), "not a law")

      # (the process of partition_heals/3 is no law)
      refused(registries("typo", finally: [{D, :cut_and_heal, [[:right], 0]}]), "not a law")
    end

    test "a law with a number of arguments that is not its own" do
      law = {D, :at_most_once, [{@fix, :counted}]}
      refused(registries("args", invariants: [law]), "has 1 arguments, the law takes 2")
      # (an existing law, without its mode)
      law = {D, :converges, [:state, @both]}
      refused(registries("args", finally: [law]), "has 2 arguments, the law takes 3")
    end

    test "agreed_owner: nodes, instances and the processes that may own" do
      owner = {@fix, :owner}
      law = Laws.agreed_owner(owner, [:ca], [left: :na, rigth: :nb], key: :key)
      refused(registries("names", finally: [law]), ":rigth is not a node of the scenario")

      law = Laws.agreed_owner(owner, [:ca], [left: :na, right: :nbb], key: :key)
      refused(registries("names", finally: [law]), "the instance :nbb is not a process")

      law = Laws.agreed_owner(owner, [:ca], [left: :nb, right: :na], key: :key)
      refused(registries("names", finally: [law]), ":nb is on the node :right, not :left")

      # :cb is not in this scenario
      msg =
        refused(registries("names", finally: [agreed()]), ":cb is not a process of the scenario")

      assert msg =~ "GlaPlus.Laws.agreed_owner" and msg =~ "[:na, :nb, :ca]"

      assert %Scenario{} = Scenario.new(registries("names", finally: [agreed([:ca])]))
      assert %Scenario{} = Scenario.new(registries("names", finally: [agreed(:any)]))
    end

    test "answered_agrees and covers_unanswered: the callers" do
      law = Laws.answered_agrees({@fix, :outcome}, {@fix, :agrees?}, [:alise])
      caller = {Fix.RemoteCall, :asks_once, [{:pid, :counter}]}
      msg = refused(counter("names", caller, finally: [law]), ":alise is not a process")
      assert msg =~ "GlaPlus.Laws.answered_agrees" and msg =~ ":alice"

      cover = Laws.covers_unanswered({@fix, :outcome}, {@fix, :agrees?}, [:alise], :not_counted)
      msg = refused(counter("names", caller, cover: [cover]), ":alise is not a process")
      assert msg =~ "GlaPlus.Laws.covers_unanswered"

      assert %Scenario{} =
               Scenario.new(counter("names", caller, finally: [@answered], invariants: [@once]))
    end
  end

  # The functions are Elixir: on a view written by hand they say what
  # the law says, case by case.
  describe "the functions, on a view written here" do
    defp view(more) do
      Map.merge(
        %{
          down: [],
          links: [{:left, :right}],
          pids: %{ca: :p1, cb: :p2, gone: :p3},
          alive: %{ca: true, cb: true, gone: false},
          started: [{:p9, true}, {:p8, false}],
          state: %{},
          result: %{}
        },
        Map.new(more)
      )
    end

    def names(view, registry), do: view.state[registry]
    def names(view, registry, key), do: Map.get(view.state[registry], key)
    def effects(view), do: view.state.effects
    def requests(view), do: view.state.requests
    def result(view, caller), do: Map.get(view.result, caller, :pending)
    def is?(view, _caller, answer), do: view.state.server == answer
    def is_not_boolean(_view, _caller, _answer), do: :yes

    @me __MODULE__
    defp agreed_on(a, b, among, more \\ [], mode \\ :linked) do
      D.agreed_owner(
        view([state: %{na: a, nb: b}] ++ more),
        {@me, :names},
        :no_key,
        among,
        @both,
        mode
      )
    end

    test "agreed_owner" do
      # the same living process, by pid or by name, one of those named
      assert agreed_on(:p1, :p1, [:ca, :cb])
      assert agreed_on(:p1, :ca, [:ca])
      assert agreed_on(:p1, :p1, :any)
      # a process started during the run has no name: :any
      assert agreed_on(:p9, :p9, :any)
      refute agreed_on(:p9, :p9, [:ca, :cb])
      # not the same; not alive; not one of those named; nobody
      refute agreed_on(:p1, :p2, [:ca, :cb])
      refute agreed_on(:p3, :p3, :any)
      refute agreed_on(:p8, :p8, :any)
      refute agreed_on(:p2, :p2, [:ca])
      refute agreed_on(nil, nil, :any)
      refute agreed_on(:p1, nil, :any)

      # apart: :linked says nothing, :always does
      assert agreed_on(:p1, :p2, :any, links: [])
      refute agreed_on(:p1, :p2, :any, [links: []], :always)
      # a node that is down has no instance; none at all holds
      assert agreed_on(:p1, :p2, :any, down: [:right])
      refute agreed_on(:p3, :p2, :any, down: [:right])
      assert agreed_on(nil, nil, :any, down: [:left, :right])

      # with a key
      v = view(state: %{na: %{k: :p1}, nb: %{k: :p1, j: :p2}})
      assert D.agreed_owner(v, {@me, :names}, {:key, :k}, [:ca], @both, :linked)
      refute D.agreed_owner(v, {@me, :names}, {:key, :j}, :any, @both, :linked)
    end

    test "at_most_once" do
      once = fn effects, requests ->
        v = view(state: %{effects: effects, requests: requests})
        asked = if is_integer(requests), do: requests, else: {@me, :requests}
        D.at_most_once(v, {@me, :effects}, asked)
      end

      assert once.(0, 1) and once.(1, 1) and once.([], 0) and once.([10], 1)
      refute once.(2, 1)
      # a list counts with its repetitions
      refute once.([10, 10], 1)
      assert once.([10, 10], 2)
      # the requests, from the view: a number, or a list without its repetitions
      assert once.([:a], [:r1, :r1])
      refute once.([:a, :a], [:r1, :r1])
      assert once.([:a, :b], [:r1, :r2, :r1])
      assert once.(2, [:r1, :r2])
      v = view(state: %{effects: 2, requests: 2})
      assert D.at_most_once(v, {@me, :effects}, {@me, :effects})
      # neither a number nor a list: an error, not a pass
      assert_raise ErlangError, ~r/not_a_count/, fn -> once.(nil, 1) end
      assert_raise ErlangError, ~r/not_a_count/, fn -> once.(1, :many) end
    end

    test "answered_agrees and covers_unanswered" do
      law = fn results, server, agrees ->
        v = view(result: results, state: %{server: server})
        D.answered_agrees(v, {@me, :result}, {@me, agrees}, [:alice, :bob])
      end

      assert law.(%{alice: {:answered, 1}, bob: {:answered, 1}}, 1, :is?)
      refute law.(%{alice: {:answered, 1}, bob: {:answered, 2}}, 1, :is?)
      refute law.(%{bob: {:answered, 2}}, 1, :is?)
      # no answer: whatever the server has
      assert law.(%{alice: :unknown}, 0, :is?) and law.(%{alice: :unknown}, 1, :is?)
      assert law.(%{}, 7, :is?)
      # an outcome that is none of the three, an agrees that is no boolean
      assert_raise ErlangError, ~r/not_an_outcome/, fn -> law.(%{alice: {:ok, 1}}, 1, :is?) end

      assert_raise ErlangError, ~r/not_a_boolean/, fn ->
        law.(%{alice: {:answered, 1}}, 1, :is_not_boolean)
      end

      cover = fn results, server, answer ->
        v = view(result: results, state: %{server: server})
        D.covers_unanswered(v, {@me, :result}, {@me, :is?}, [:alice, :bob], answer)
      end

      assert cover.(%{bob: :unknown}, 1, 1)
      refute cover.(%{bob: :unknown}, 0, 1)
      refute cover.(%{bob: {:answered, 1}}, 1, 1)
      refute cover.(%{}, 1, 1)
    end
  end

  describe "agreed_owner, in the model" do
    @describetag :tlc

    @tag :full
    test "one client registers and lives: both registries name it" do
      r = run(registries("owner", finally: [Laws.ends_linked([:left, :right]), agreed([:ca])]))
      passes(r)

      # ... and it is not one of those that may own: the law is false
      r = run(registries("owner_other", finally: [agreed([:na])]))
      fails(r, "agreed_owner/6")
    end

    @tag :full
    test "the owner has ended: converges and exactly_one pass, agreed_owner does not" do
      alone = [
        Laws.converges({@fix, :key_owner}, @both),
        Laws.exactly_one({@fix, :named?}, left: {:na, :ca}),
        Laws.exactly_one({@fix, :named?}, right: {:nb, :ca})
      ]

      r = run(registries("dead_alone", keep_alive: [], finally: alone))
      passes(r)

      r = run(registries("dead", keep_alive: [], finally: [agreed([:ca])]))
      fails(r, "agreed_owner/6")
    end

    @tag :full
    test "each registry names one, and not the same: exactly_one passes, agreed_owner does not" do
      two = [
        nodes: [left: [:na, :ca], right: [:nb, :cb]],
        clients: [
          ca: {Fix.DistLaws, :register, [{:pid, :na}, :key]},
          cb: {Fix.DistLaws, :register, [{:pid, :nb}, :key]}
        ],
        keep_alive: [:ca, :cb]
      ]

      each = [
        Laws.exactly_one({@fix, :named?}, left: {:na, :ca}, right: {:na, :cb}),
        Laws.exactly_one({@fix, :named?}, left: {:nb, :ca}, right: {:nb, :cb})
      ]

      r = run(registries("two_each", two ++ [finally: each]))
      passes(r)

      r = run(registries("two", two ++ [finally: [agreed()]]))
      fails(r, "agreed_owner/6")
      # both were answered :ok and both live; the registries differ
      assert List.last(r.trace)

      # (converges finds this one too)
      r =
        run(
          registries(
            "two_converges",
            two ++ [finally: [Laws.converges({@fix, :key_owner}, @both)]]
          )
        )

      fails(r, "converges/4")
    end
  end

  describe "at_most_once, in the model" do
    @describetag :tlc

    @tag :full
    test "examples/retry: what the invariant written there gives" do
      law = Laws.at_most_once({Example.LedgerLaws, :entries}, 1)

      for {file, kind} <- [{"retry.exs", :counterexample}, {"retry_with_id.exs", :pass}] do
        scenario = Scenario.load("examples/retry/" <> file)
        assert scenario.invariants == [{Example.LedgerLaws, :at_most_once}]
        by_hand = report(file <> " by hand", Check.run(scenario))

        r =
          report(
            file,
            Check.run(%{scenario | name: scenario.name <> "_law", invariants: [law]})
          )

        assert {r.kind, by_hand.kind} == {kind, kind}, Check.format(r)
        assert r.stats.distinct == by_hand.stats.distinct

        if kind == :counterexample do
          assert r.property == @law <> "at_most_once/3"
          assert by_hand.property =~ "Example.LedgerLaws.at_most_once/1"
          # the same run: the ledger handles the request twice, and
          # between the two the payer is told that the node is gone
          assert Enum.map(r.trace, & &1.text) == Enum.map(by_hand.trace, & &1.text)
          texts = Enum.map(r.trace, & &1.text)
          assert Enum.count(texts, &(&1 =~ "handle_call({:add, 10})")) == 2
          assert Enum.any?(texts, &(&1 =~ "the call exits with {{:nodedown, :bank}"))
        else
          assert r.exhaustive
        end
      end
    end

    @tag :full
    test "Fix.RemoteCall: a caller that asks again after nodedown, and one that does not" do
      r =
        run(
          counter("insists", {Fix.RemoteCall, :insists, [{:pid, :counter}]}, invariants: [@once])
        )

      fails(r, "at_most_once/3")

      r =
        run(
          counter("once", {Fix.RemoteCall, :asks_once, [{:pid, :counter}]}, invariants: [@once])
        )

      passes(r)

      # the requests from the view (one id, sent twice): the same
      law = Laws.at_most_once({@fix, :counted}, {@fix, :asked})

      r =
        run(
          counter("insists_ids", {Fix.RemoteCall, :insists, [{:pid, :counter}]},
            invariants: [law]
          )
        )

      fails(r, "at_most_once/3")
    end

    @tag :full
    test "a call that times out, on one node: asked again, counted twice" do
      timed = fn name, again ->
        run(%{
          name: "laws121_timed_" <> name,
          files: @files,
          servers: [counter: {Fix.RemoteCall.Counter, 0}],
          clients: [alice: {@fix, :hurries, [{:pid, :counter}, again]}],
          bounds: %{max_call_timeouts: 1},
          invariants: [@once]
        })
      end

      fails(timed.("again", :again), "at_most_once/3")
      passes(timed.("once", :once))
    end
  end

  describe "answered_agrees, in the model" do
    @describetag :tlc

    test "a caller that returns nodedown as it is: a pass, with both things seen behind it" do
      r =
        run(
          counter("unknown", {Fix.RemoteCall, :asks_once, [{:pid, :counter}]},
            finally: [@answered],
            invariants: [@answered],
            cover: [
              counted:
                Laws.covers_unanswered(
                  {@fix, :outcome},
                  {@fix, :agrees?},
                  [:alice],
                  {:counted, 1}
                ),
              not_counted:
                Laws.covers_unanswered({@fix, :outcome}, {@fix, :agrees?}, [:alice], :not_counted)
            ]
          )
        )

      passes(r)
    end

    test "a caller that takes nodedown for not counted: a counterexample" do
      r = run(counter("denies", {@fix, :denies, [{:pid, :counter}]}, finally: [@answered]))
      fails(r, "answered_agrees/4")
      texts = Enum.map(r.trace, & &1.text)
      assert Enum.any?(texts, &(&1 =~ "handle_call(:inc)"))
      assert Enum.any?(texts, &(&1 =~ "nodedown"))
    end

    test "the caller that asks again passes it: that one is at_most_once's" do
      r =
        run(
          counter("insists_answered", {Fix.RemoteCall, :insists, [{:pid, :counter}]},
            finally: [@answered]
          )
        )

      passes(r)
    end

    test "an outcome function that returns something else stops the check" do
      law = Laws.answered_agrees({@fix, :raw}, {@fix, :agrees?}, [:alice])
      r = run(counter("raw", {Fix.RemoteCall, :asks_once, [{:pid, :counter}]}, finally: [law]))
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "not_an_outcome", r.reason
    end
  end
end
