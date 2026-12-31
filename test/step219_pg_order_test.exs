defmodule GlaPlus.Step219PgOrderTest do
  @moduledoc """
  The order of the members of a `:pg` group that come from another node.
  Up to OTP 28 a scope that is asked for its members gives them in the
  order of their pids (docs/STEP41.md, step 219).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelCase, RealRuns, ThreeNodes, TwoNodes}
  @moduletag :tlc
  @moduletag timeout: 240_000
  @file_ "test/fixtures/pg_order.ex"
  @by_pid System.otp_release() < "29"

  setup_all do
    id = "#{System.pid()}_#{System.unique_integer([:positive])}"
    dir = Path.join(System.tmp_dir!(), "pg_order_#{id}")
    on_exit(fn -> File.rm_rf!(dir) end)
    :ok = TwoNodes.compile(dir, [])
    :ok = ThreeNodes.compile(dir, [])
    :ok = ModelCase.write_fixture(dir, @file_)
    {:ok, dir: dir}
  end

  defp scenario(name, clients, nodes) do
    %{
      name: "pg_order_#{name}",
      files: [@file_],
      clients: for({p, fun, args} <- clients, do: {p, {Fix.PgOrder, fun, args}}),
      nodes: nodes,
      keep_alive: Keyword.keys(Enum.map(clients, fn {p, fun, _} -> {p, fun} end)),
      bounds: %{max_spawns: 5},
      checks: [:one_outcome]
    }
  end

  defp model(left, right, options \\ %{}) do
    clients = [{:alice, left, [{:pid, :bob}]}, {:bob, right, [{:pid, :alice}]}]
    nodes = [left: [:alice], right: [:bob]]
    scenario = scenario("#{left}_#{right}", clients, nodes) |> Map.merge(options)
    Check.run(scenario, one_outcome_trace: false)
  end

  # Every end of the model, as {alice's, bob's}. Two of the programs have a
  # run in which the scopes meet between the joins (docs/STEP41.md, step
  # 220): up to OTP 28 alice is never told of the first and waits for ever,
  # or her scope ends, and she with it. OTP 29 tells her later, or of a leave
  # alone (@met_between).
  defp ends(r, left \\ nil)

  defp ends(r, :told_waits) when @by_pid do
    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
    for %{alice: {:ok, a}, bob: {:ok, b}} <- r.terminals, uniq: true, do: {a, b}
  end

  defp ends(r, _) do
    assert r.exhaustive and r.property in [nil, "one_outcome"], Check.format(r)
    ends = r.terminals |> Enum.map(&{&1.alice, &1.bob}) |> Enum.uniq() |> Enum.sort()
    assert r.kind == if(length(ends) == 1, do: :pass, else: :counterexample), Check.format(r)
    for {{:ok, a}, {:ok, b}} <- ends, do: {a, b}
  end

  # one run on two real nodes, with the moment held
  defp real(dir, left, right) do
    {{:ok, a}, {:ok, b}} = RealRuns.two(dir, Fix.PgOrder, left, right)
    {a, b}
  end

  # {alice's function, bob's, what bob's node has (or bob's result),
  #  what the BEAM has by pid, what it has in the order of the joins,
  #  what the model has beside it up to OTP 28, and on every OTP}
  @cases [
    # two processes in one call, in two calls, each by itself, one that left
    # and joined again: the scope of the reader starts when all have joined
    {:reads, :one_call, [0, 1], [1, 0], [0, 1], [[0, 1]], []},
    {:reads, :two_calls, [0, 1], [1, 0], [0, 1], [[0, 1]], []},
    {:reads, :each_itself, [0, 1], [1, 0], [0, 1], [[0, 1]], []},
    {:reads, :again, [0, 1], [1, 0], [0, 1], [[0, 1]], []},
    # (joined as 1, 2, 0: it is the order of the pids, not the reverse)
    {:reads, :three, [1, 2, 0], [2, 1, 0], [1, 2, 0],
     [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1]], []},
    # it does not change, and two groups of a node have the same
    {:reads_twice, :one_call, [0, 1], [[1, 0], [1, 0]], [[0, 1], [0, 1]], [[[0, 1], [0, 1]]], []},
    {:reads_groups, :two_groups, [0, 1], [[1, 0], [1, 0]], [[0, 1], [1, 0]], [[[0, 1], [0, 1]]],
     []},
    # the snapshots of the monitors
    {:snapshot, :one_call, [0, 1], [1, 0], [0, 1], [[0, 1]], []},
    {:scope_snapshot, :one_call, [0, 1], [1, 0], [0, 1], [[0, 1]], []},
    # a join when the scopes know each other comes as it is ...
    {:reads_after, :joins_after, :ok, [0, 1], [0, 1], [[1, 0]], []},
    # ... and is replaced if the other scope is asked once more
    {:reads_before_and_after, :joins_between, :ok, {[0, 1], [1, 0]}, {[0, 1], [0, 1]},
     [{[0, 1], [0, 1]}, {[1, 0], [1, 0]}], []},
    # the message of a monitor. (Alice can also find both in the snapshot.)
    {:told, :one_call_held, :ok, {:told, [[1, 0]]}, {:told, [[0, 1]]},
     [{:told, [[0, 1]]}, {:found, [1, 0]}], [{:found, [0, 1]}]},
    {:told, :two_calls_held, :ok, {:told, [[1, 0]]}, {:told, [[0, 1]]},
     [{:told, [[0, 1]]}, {:found, [1, 0]}], [{:found, [0, 1]}]},
    # Both scopes run, and have not met when the two join by a call each:
    # one message with both. One for each comes if they have.
    {:told_waits, :joins_unknown, :ok, [[1, 0]], [[0, 1]], [[[0, 1]]], [[[1], [0]]]},
    # nothing is told of a process that has left again before they meet
    {:told_nothing, :joins_and_leaves, :ok, :nothing, :nothing, [], [:join]}
  ]
  @fast [{:reads, :one_call}, {:told_waits, :joins_unknown}]
  # what the model has beside that on OTP 29 (step 220)
  @met_between %{told_waits: [[[0], [1]]], told_nothing: [:leave]}

  for {left, right, bobs, by_pid, by_join, others, always} <- @cases do
    if {left, right} not in @fast, do: @tag(:full)

    test "#{left} and #{right}: the model has what the nodes do", %{dir: dir} do
      bobs = unquote(Macro.escape(bobs))
      others = if @by_pid, do: unquote(Macro.escape(others)), else: []
      beam = if @by_pid, do: unquote(Macro.escape(by_pid)), else: unquote(Macro.escape(by_join))
      between = if @by_pid, do: [], else: unquote(Macro.escape(@met_between[left] || []))
      expected = Enum.uniq([beam | others ++ between ++ unquote(Macro.escape(always))])

      assert real(dir, unquote(left), unquote(right)) == {beam, bobs}
      r = model(unquote(left), unquote(right), %{allow_crash: unquote(left) == :told_nothing})
      assert ends(r, unquote(left)) |> Enum.sort() == Enum.sort(for e <- expected, do: {e, bobs})
    end
  end

  # `pg_order: :by_start`: the answer of a scope has one order, that of the
  # real nodes above. (A second answer and the time when the scopes meet are
  # explored as before.)
  @by_start [
    {:reads, :one_call, []},
    {:reads, :two_calls, []},
    {:reads, :each_itself, []},
    {:reads, :again, []},
    {:reads, :three, []},
    {:reads_twice, :one_call, []},
    {:reads_groups, :two_groups, []},
    {:snapshot, :one_call, []},
    {:scope_snapshot, :one_call, []},
    {:reads_after, :joins_after, [[1, 0]]},
    # (the orders of two joins that come one after the other are in both)
    {:told_waits, :joins_unknown, [[[1], [0]]]}
  ]
  for {left, right, others} <- @by_start do
    if {left, right} != {:reads, :three}, do: @tag(:full)

    test "pg_order: :by_start, #{left} and #{right}: the order of the nodes" do
      {_, _, bobs, by_pid, by_join, _, always} =
        List.keyfind(
          Enum.filter(unquote(Macro.escape(@cases)), &(elem(&1, 1) == unquote(right))),
          unquote(left),
          0
        )

      between = unquote(Macro.escape(@met_between[left] || []))
      others = if @by_pid, do: unquote(Macro.escape(others)), else: always ++ between
      expected = Enum.uniq([if(@by_pid, do: by_pid, else: by_join) | others])
      r = model(unquote(left), unquote(right), %{pg_order: :by_start})
      assert Enum.sort(ends(r, unquote(left))) == Enum.sort(for e <- expected, do: {e, bobs})
      assert Enum.any?(r.assumptions, &(&1 =~ "pg_order: :by_start")) == @by_pid
    end
  end

  test "pg_order: the default is :any, and no other value is taken" do
    s =
      scenario("option", [{:alice, :reads, [{:pid, :bob}]}, {:bob, :one, [{:pid, :alice}]}],
        left: [:alice],
        right: [:bob]
      )

    assert GlaPlus.Scenario.new(s).pg_order == :any
    assert GlaPlus.Scenario.pg_order_assumptions(GlaPlus.Scenario.new(s)) == []

    assert_raise ArgumentError, ~r/pg_order/, fn ->
      GlaPlus.Scenario.new(Map.put(s, :pg_order, :by_pid))
    end
  end

  test "one process in a group has one order" do
    r = model(:reads, :one)
    assert r.kind == :pass and ends(r) == [{[0], [0]}], Check.format(r)
  end

  @tag :full
  test "a program that takes the order of the joins for granted", %{dir: dir} do
    r = model(:first_is_first, :one_call)

    if @by_pid do
      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
      assert ends(r) == [{false, [0, 1]}, {true, [0, 1]}]
    else
      assert r.kind == :pass and ends(r) == [{true, [0, 1]}], Check.format(r)
    end

    assert real(dir, :first_is_first, :one_call) == {not @by_pid, [0, 1]}
  end

  # Not modelled, and why "the order of the pids" is no rule for the model:
  # a process that joined twice is there twice, side by side; and with more
  # than 32 processes the map has another order.
  @tag :full
  test "real nodes: a process that joined twice, and 40 processes", %{dir: dir} do
    assert real(dir, :reads, :twice) ==
             {if(@by_pid, do: [1, 0, 0], else: [0, 1, 0]), [0, 1, 0]}

    joined = Enum.to_list(0..39)
    {many, ^joined} = real(dir, :reads, :many)
    assert Enum.sort(many) == joined

    if @by_pid,
      do: assert(many not in [joined, Enum.reverse(joined)]),
      else: assert(many == joined)
  end

  @tag :full
  test "three nodes: the same order wherever it is told", %{dir: dir} do
    clients = [
      {:alice, :third_reads, [{:pid, :bob}, {:pid, :carol}]},
      {:bob, :third_bob, [{:pid, :alice}, {:pid, :carol}]},
      {:carol, :third_carol, [{:pid, :alice}, {:pid, :bob}]}
    ]

    r =
      Check.run(
        scenario("three", clients, a: [:alice], b: [:bob], c: [:carol]),
        one_outcome_trace: false
      )

    assert r.exhaustive and r.property in [nil, "one_outcome"], Check.format(r)
    ends = for t <- r.terminals, uniq: true, do: {t.alice, t.bob, t.carol}

    orders = if @by_pid, do: [[0, 1], [1, 0]], else: [[0, 1]]
    assert Enum.sort(ends) == for(o <- orders, do: {{:ok, o}, {:ok, [0, 1]}, {:ok, o}})

    beam = if @by_pid, do: [1, 0], else: [0, 1]

    assert RealRuns.three(dir, Fix.PgOrder, [:third_reads, :third_bob, :third_carol]) ==
             {{:ok, beam}, {:ok, [0, 1]}, {:ok, beam}}
  end
end
