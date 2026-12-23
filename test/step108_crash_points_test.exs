defmodule GlaPlus.Step108CrashPointsTest do
  @moduledoc """
  Crash points: `ets_steps: :owner`, `yield_after:` and
  `extra_steps_in:`.

  A process is killed between two of its steps. A write of a table by
  its owner is no step (nobody else can see the table), and neither is
  a call of a function, so a callback that writes two rows is one step
  and no exit signal comes between the rows. Step 104 found what that
  hides: a shard of Group killed between two requests to the process
  that owns its tables.

  The scenario here: a server whose table has an heir writes two rows
  in one callback; another process asks for the write and kills the
  server at any moment after; the heir reads what is left.

    * as it was: the rows are both there or both not, in every run;
    * `ets_steps: :owner` (every write of a table ends a step): one row
      without the other is found;
    * the same server with two requests to a store, each a row and its
      index: `yield_after: [{Store, :put, 3}]` finds the first request
      without the second and never a row without its index;
      `ets_steps: :owner` finds that too;
    * `extra_steps_in:` names the processes that have the steps: with
      the server, found; with another process, as it was;
    * two writes of one closure (`Enum.each/2`) and two in the protected
      part of one try are steps too (where the translator cannot cut,
      code written as one operator, the result says that it is not
      exhaustive, as with `shared_ets`);
    * with `node_steps: :together` the ends of runs are the same as
      with the steps apart (a process that could send the exit signal
      is not asleep, so nothing is joined over a crash point);
    * a function of `yield_after:` that the code does not call is an
      error;
    * on the BEAM: the server stopped between the two writes and killed
      there leaves the first row to the heir.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag timeout: 600_000
  @fixture "test/fixtures/crash_points.ex"
  @props Fix.CrashPointsProps
  @compile {:no_warn_undefined, [Fix.CrashPoints, Fix.CrashPoints.Store, Fix.CrashPointsProps]}

  defp scenario(name, what, opts) do
    {killer, opts} = Keyword.pop(opts, :killer, :killer)

    Map.merge(
      %{
        name: "crash_points_" <> name,
        files: [@fixture],
        servers: [writer: {Fix.CrashPoints, {{:pid, :heir}, nil}}],
        clients: [
          heir: {Fix.CrashPoints, :heir, []},
          killer: {Fix.CrashPoints, killer, [{:pid, :writer}, what]}
        ],
        expect_exit: [writer: :killed],
        observe: {@props, :left},
        bounds: %{max_int: 100, max_mailbox: 4}
      },
      Map.new(opts)
    )
  end

  defp run(name, what, opts), do: Check.run(scenario(name, what, opts))

  defp left(r), do: r.terminals |> Enum.map(fn {:ok, rows} -> rows end) |> Enum.sort()

  @none {nil, nil, nil, nil}

  describe "two rows in one callback" do
    test "as it was: both rows or none" do
      r = run("pair", :pair, finally: [{@props, :rows_together}])
      assert r.kind == :pass, Check.format(r)
      assert left(r) == Enum.sort([@none, {1, 1, nil, nil}])
    end

    @tag :full
    test "ets_steps: :owner -- one row without the other is found" do
      r = run("pair_owner", :pair, ets_steps: :owner, finally: [{@props, :rows_together}])
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.CrashPointsProps.rows_together/1"
      assert Enum.any?(r.assumptions, &String.starts_with?(&1, "ets_steps: :owner"))

      r = run("pair_owner_ends", :pair, ets_steps: :owner)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert left(r) == Enum.sort([@none, {1, nil, nil, nil}, {1, 1, nil, nil}])
    end

    @tag :full
    test "extra_steps_in: the processes that have the steps" do
      r = run("pair_in_writer", :pair, ets_steps: :owner, extra_steps_in: [:writer])
      assert left(r) == Enum.sort([@none, {1, nil, nil, nil}, {1, 1, nil, nil}])

      r = run("pair_in_heir", :pair, ets_steps: :owner, extra_steps_in: [:heir])
      assert r.kind == :pass, Check.format(r)
      assert left(r) == Enum.sort([@none, {1, 1, nil, nil}])

      assert_raise ArgumentError, ~r/extra_steps_in/, fn ->
        run("pair_in_nobody", :pair, ets_steps: :owner, extra_steps_in: [:nobody])
      end
    end

    @tag :full
    test "writes of one closure, and in the protected part of one try, are steps too" do
      for what <- [:closure, :in_try] do
        r = run("#{what}_owner", what, ets_steps: :owner)
        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert left(r) == Enum.sort([@none, {1, nil, nil, nil}, {1, 1, nil, nil}])
      end
    end
  end

  describe "two requests to a store" do
    @whole [@none, {1, nil, 1, nil}, {1, 1, 1, 1}]
    @torn [{1, nil, nil, nil}, {1, 1, 1, nil}]

    test "as it was: both requests or none" do
      r = run("requests", :requests, finally: [{@props, :rows_together}])
      assert r.kind == :pass, Check.format(r)
      assert left(r) == Enum.sort([@none, {1, 1, 1, 1}])
    end

    @tag :full
    test "yield_after: between two requests, not inside one" do
      opts = [yield_after: [{Fix.CrashPoints.Store, :put, 3}]]
      r = run("requests_yield", :requests, opts ++ [finally: [{@props, :rows_together}]])
      assert r.kind == :counterexample, Check.format(r)

      r = run("requests_yield_ends", :requests, opts ++ [finally: [{@props, :no_torn_request}]])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert left(r) == Enum.sort(@whole)

      assert Enum.any?(
               r.assumptions,
               &(&1 == "yield_after: the return of Fix.CrashPoints.Store.put/3 ends a step")
             )
    end

    @tag :full
    test "ets_steps: :owner -- inside a request too" do
      r =
        run("requests_owner", :requests, ets_steps: :owner, finally: [{@props, :no_torn_request}])

      assert r.kind == :counterexample, Check.format(r)

      r = run("requests_owner_ends", :requests, ets_steps: :owner)
      assert r.kind == :pass, Check.format(r)
      assert left(r) == Enum.sort(@whole ++ @torn)
    end

    test "a function of yield_after: that is not called is an error" do
      assert_raise ArgumentError, ~r/yield_after/, fn ->
        run("requests_typo", :requests, yield_after: [{Fix.CrashPoints.Store, :put, 2}])
      end
    end
  end

  # The same scenario on two nodes (a process of another node that does
  # nothing), with the steps of a node apart and together.
  describe "with node_steps: :together" do
    defp two_nodes(name, what, opts) do
      run(
        name,
        what,
        [
          clients: [
            heir: {Fix.CrashPoints, :heir, []},
            killer: {Fix.CrashPoints, opts[:killer] || :killer, [{:pid, :writer}, what]},
            bystand: {Fix.CrashPoints, :bystander, []}
          ],
          nodes: [a: [:writer, :heir, :killer], b: [:bystand]],
          clock: :quiet
        ] ++ Keyword.delete(opts, :killer)
      )
    end

    defp together?(r),
      do: Enum.any?(r.assumptions, &String.starts_with?(&1, "node_steps: :together"))

    for {label, opts} <- [
          owner: [ets_steps: :owner],
          yield: [yield_after: [{Fix.CrashPoints.Store, :put, 3}]]
        ] do
      @tag :full
      test "#{label}: the same ends of runs apart and together" do
        opts = unquote(Macro.escape(opts))
        apart = two_nodes("nodes_#{unquote(label)}_apart", :requests, opts)

        together =
          two_nodes(
            "nodes_#{unquote(label)}_together",
            :requests,
            [node_steps: :together] ++ opts
          )

        assert apart.kind == :pass and together.kind == :pass, Check.format(together)
        refute together?(apart)
        assert together?(together)
        assert left(together) == left(apart)
        assert length(left(apart)) > 2
      end

      # the killer sleeps first: under the quiet clock the writer has
      # done both requests when the sleep ends (the clock does not move
      # while the writer can take a step), apart and together
      if label not in [:yield], do: @tag(:full)

      test "#{label}: a killer that sleeps first comes after both requests" do
        opts = [killer: :late_killer] ++ unquote(Macro.escape(opts))
        apart = two_nodes("nodes_#{unquote(label)}_late_apart", :requests, opts)

        together =
          two_nodes(
            "nodes_#{unquote(label)}_late_together",
            :requests,
            [node_steps: :together] ++ opts
          )

        assert apart.kind == :pass and together.kind == :pass, Check.format(together)
        assert left(apart) == [{1, 1, 1, 1}]
        assert left(together) == [{1, 1, 1, 1}]
        assert together.stats.distinct <= apart.stats.distinct
      end
    end
  end

  # The BEAM: the server tells the test when it is between its two
  # writes and waits there; killed there, it leaves the first row.
  describe "on the BEAM" do
    setup do
      Code.put_compiler_option(:ignore_module_conflict, true)
      Code.compile_file(@fixture)
      :ok
    end

    test "killed between the two writes: the heir has the first row only" do
      for {what, expected} <- [pair: {1, nil, nil, nil}, requests: {1, nil, 1, nil}] do
        {:ok, pid} = GenServer.start(Fix.CrashPoints, {self(), self()})
        GenServer.cast(pid, what)
        assert_receive {:between, ^pid}, 1_000
        Process.exit(pid, :kill)
        assert_receive {:"ETS-TRANSFER", :crash_points, ^pid, nil}, 1_000
        assert Fix.CrashPoints.read() == expected
        :ets.delete(:crash_points)
      end
    end
  end
end
