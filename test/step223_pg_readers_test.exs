defmodule GlaPlus.Step223PgReadersTest do
  @moduledoc """
  Readers of a `:pg` group that cannot tell the order of its members, and
  when the order is chosen for those that can (docs/STEP41.md, step 223).

  Each program is checked twice: as it is, and with GLA_PG_ORDER=eager,
  where every order is a state from the moment an answer comes (the model
  before this step). The ends have to be the same.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelCase, RealRuns, ReplayRuns, TwoNodes}
  alias GlaPlus.Fuzz.Race
  @moduletag :tlc
  @moduletag timeout: 240_000
  @file_ "test/fixtures/pg_readers.ex"
  @by_pid System.otp_release() < "29"

  Code.require_file("fixtures/pg_readers.ex", __DIR__)
  @open Fix.PgReaders.readers(false, true)
  @unseen Fix.PgReaders.readers(false, false)
  @tells Fix.PgReaders.readers(true, false)
  @fast [:number, :first]

  setup_all :searches

  defp searches(context), do: ReplayRuns.start_searches(context)

  setup_all do
    id = "#{System.pid()}_#{System.unique_integer([:positive])}"
    dir = Path.join(System.tmp_dir!(), "pg_readers_#{id}")
    on_exit(fn -> File.rm_rf!(dir) end)
    :ok = TwoNodes.compile(dir, [])
    :ok = ModelCase.write_fixture(dir, @file_)
    {:ok, dir: dir}
  end

  defp model(left, right \\ :bob, args \\ []) do
    Check.run(
      %{
        # (the newer run of a name takes the directory of the older one away)
        name: "pg_readers_#{left}_#{right}#{System.get_env("GLA_PG_ORDER")}",
        files: [@file_],
        clients: [
          alice: {Fix.PgReaders, left, [{:pid, :bob}]},
          bob: {Fix.PgReaders, right, [{:pid, :alice} | args]}
        ],
        nodes: [left: [:alice], right: [:bob]],
        keep_alive: [:alice, :bob],
        bounds: %{max_spawns: 6},
        checks: [:one_outcome]
      },
      one_outcome_trace: false
    )
  end

  defp eager(left, right \\ :bob, args \\ []) do
    System.put_env("GLA_PG_ORDER", "eager")
    model(left, right, args)
  after
    System.delete_env("GLA_PG_ORDER")
  end

  defp ends(r) do
    assert r.exhaustive and r.property in [nil, "one_outcome"], Check.format(r)
    for(%{alice: {:ok, a}, bob: {:ok, :ok}} <- all(r), uniq: true, do: a) |> Enum.sort()
  end

  defp all(r) do
    assert Enum.all?(r.terminals, &match?(%{alice: {:ok, _}, bob: {:ok, _}}, &1)), Check.format(r)
    r.terminals
  end

  # {reader, real nodes up to OTP 28, on OTP 29, all ends of the model up to
  #  OTP 28, and on OTP 29}
  @real [
    {:number, {0, 2}, {0, 2}, [{0, 2}, {2, 2}], [{0, 2}, {2, 2}]},
    {:asks, {false, true}, {false, true}, [{false, true}, {true, true}],
     [{false, true}, {true, true}]},
    {:sort, {[], [0, 1]}, {[], [0, 1]}, [{[], [0, 1]}, {[0, 1], [0, 1]}],
     [{[], [0, 1]}, {[0, 1], [0, 1]}]},
    {:clauses, {:nobody, :somebody}, {:nobody, :somebody},
     [{:nobody, :somebody}, {:somebody, :somebody}],
     [{:nobody, :somebody}, {:somebody, :somebody}]},
    {:first, {:nobody, 1}, {:nobody, 0}, [{0, 0}, {1, 1}, {:nobody, 0}, {:nobody, 1}],
     [{0, 0}, {:nobody, 0}]}
  ]
  defp like_the_nodes(dir, name, ends) do
    {_, old, new, old_ends, new_ends} = List.keyfind(@real, name, 0)
    assert ends == if(@by_pid, do: old_ends, else: new_ends)
    beam = if @by_pid, do: old, else: new
    assert RealRuns.two(dir, Fix.PgReaders, name, :bob) == {{:ok, beam}, {:ok, :ok}}
  end

  # whether the code can tell an order, as the kernel is told
  defp ordered?(r) do
    [_, ordered] =
      Regex.run(~r/^GlaPgOrdered == (TRUE|FALSE)$/m, File.read!(Path.join(r.dir, "GlaCode.tla")))

    ordered == "TRUE"
  end

  for name <- @open do
    if name not in @fast, do: @tag(:full)

    test "#{name}: the same ends without an order, in fewer states", %{dir: dir} do
      {r, e} = {model(unquote(name)), eager(unquote(name))}
      assert ends(r) == ends(e)
      refute ordered?(r)
      if List.keymember?(@real, unquote(name), 0), do: like_the_nodes(dir, unquote(name), ends(r))

      # (on OTP 29 nobody chooses an order: no fewer states to have here)
      if @by_pid,
        do: assert(r.stats.distinct < e.stats.distinct),
        else: assert(r.stats.distinct <= e.stats.distinct)
    end
  end

  for name <- @unseen do
    @tag :full
    test "#{name}: no order to tell, which is not seen: the same ends" do
      {r, e} = {model(unquote(name)), eager(unquote(name))}
      assert ends(r) == ends(e)
      assert r.stats.distinct <= e.stats.distinct
      assert ordered?(r)
    end
  end

  for name <- @tells do
    if name not in @fast, do: @tag(:full)

    test "#{name}: the order can be told, and every one is there", %{dir: dir} do
      {r, e} = {model(unquote(name)), eager(unquote(name))}
      assert ends(r) == ends(e)
      if List.keymember?(@real, unquote(name), 0), do: like_the_nodes(dir, unquote(name), ends(r))
      assert r.stats.distinct <= e.stats.distinct
      assert ordered?(r)
      after_all = for({_, last} <- ends(r), uniq: true, do: last)
      assert length(after_all) == if(@by_pid, do: 2, else: 1), inspect(ends(r))
    end
  end

  # The control: get_members/2 in `hd` taken for a read whose order makes no
  # difference loses what the nodes do, or what they could.
  test "a wrong classification loses an end" do
    right = ends(model(:first))
    wrong = ends(model(:wrong_first))

    if @by_pid do
      assert right == [{0, 0}, {1, 1}, {:nobody, 0}, {:nobody, 1}]
      assert length(wrong) == 2 and wrong -- right == []
      # ... and not for another reason: the other kernel has them all
      assert ends(eager(:wrong_first)) == right
    else
      assert right == [{0, 0}, {:nobody, 0}]
    end
  end

  # Both scopes run from the start, and alice has a member of her own: the
  # second answer moves bob's in front of hers, if it has another order.
  for {left, right} <- [mine_first: :both, mine_length: :both, mine_mixed: :both_groups] do
    @tag :full
    test "#{left} and #{right}: members of two nodes in one group" do
      {r, e} = {model(unquote(left), unquote(right)), eager(unquote(left), unquote(right))}
      assert ends(r) == ends(e)

      if @by_pid,
        do: assert(r.stats.distinct < e.stats.distinct),
        else: assert(r.stats.distinct <= e.stats.distinct)
    end
  end

  # Two choices of the kernel that no program above needs: {the ends up to
  # OTP 28, on OTP 29, the kernel without the choice (as with_kernel/2 takes
  # it), its ends up to OTP 28}. On OTP 29 nobody chooses an order, so there
  # the ends are fewer, and the same without the choice.
  #
  # own_in_front: [0, 2, 1] is alice's own member before bob's two, the last
  # that joined first. A second answer puts them before hers only if it has
  # the other order, [1, 2, 0]. So [2, 1, 0] is impossible: that is what
  # comes of PgUnsure left out.
  # watches: the watcher is told a list, so the order is chosen with it.
  @choices [
    {:own_in_front, :one_by_one,
     [
       {[0, 1, 2], [0, 1, 2]},
       {[0, 2, 1], [0, 2, 1]},
       {[0, 2, 1], [1, 2, 0]},
       {[1, 2, 0], [1, 2, 0]}
     ], [{[0, 2, 1], [0, 2, 1]}],
     {"PgUnsure(old, rows) ==\n  /\\ FALSE\n",
      "PgUnsure(old, rows) ==\n  /\\ \\E e, f \\in rows : e[4] # f[4]\n"},
     [
       {[0, 1, 2], [0, 1, 2]},
       {[0, 2, 1], [0, 2, 1]},
       {[0, 2, 1], [1, 2, 0]},
       {[0, 2, 1], [2, 1, 0]},
       {[1, 2, 0], [1, 2, 0]},
       {[2, 1, 0], [2, 1, 0]}
     ]},
    {:watches, :both_groups,
     [
       {false, [0, 1], 2, [0, 1]},
       {false, [1, 0], 2, [1, 0]},
       {true, [0, 1], 2, [0, 1]},
       {true, [1, 0], 2, [1, 0]}
     ], [{false, [0, 1], 2, [0, 1]}, {true, [0, 1], 2, [0, 1]}],
     {"gla_told(g) == FALSE\n", "gla_told(g) == PgWatched(q, g)\n"},
     [
       {false, [0, 1], 2, [0, 1]},
       {false, [1, 0], 2, [1, 0]},
       {true, [0, 1], 2, [0, 1]}
     ]}
  ]
  for {left, right, old, new, mutation, wrong} <- @choices do
    @tag :full
    test "#{left} and #{right}: the ends, and others without a choice of the kernel" do
      {left, right} = {unquote(left), unquote(right)}
      {old, new} = {unquote(Macro.escape(old)), unquote(Macro.escape(new))}
      wrong = if @by_pid, do: unquote(Macro.escape(wrong)), else: new
      r = model(left, right)
      assert ends(r) == if(@by_pid, do: old, else: new)
      assert ends(eager(left, right)) == ends(r)
      assert ordered?(r)

      Race.with_kernel(unquote(mutation), fn -> assert ends(model(left, right)) == wrong end)
    end
  end

  test "four members and their number: no order, and so few states" do
    r = model(:number, :joins, [[1, 2, 3, 4]])
    assert ends(r) == [{0, 4}, {4, 4}]
    assert r.stats.distinct < 10 * model(:number).stats.distinct
  end

  # The trace has the members in an order that is none: the script compares
  # who is there (up to OTP 28 the real list is the other way round).
  @tag :full
  test "the replay of a read whose order makes no difference" do
    opts = %{
      name: "pg_readers_replay",
      files: [@file_],
      nodes: [left: [:alice], right: [:bob]],
      keep_alive: [:alice, :bob],
      clients: [
        alice: {Fix.PgReaders, :sees, [{:pid, :bob}]},
        bob: {Fix.PgReaders, :joined, [{:pid, :alice}]}
      ],
      bounds: %{max_spawns: 4},
      finally: [{Fix.PgReaders, :never_two}]
    }

    path = ReplayRuns.replay_script(__MODULE__, opts)
    assert ReplayRuns.reproduced(path) =~ "alice: {:ok, 2}"

    # ... and it does compare them
    read = ~s(answer: ["$pid": :spawned2, "$pid": :spawned3])
    other = ReplayRuns.change(path, "other.exs", read, ~s(answer: ["$pid": :spawned2]))
    ReplayRuns.could_not(other, ~r/alice, pg_members: /)
  end

  @tag :full
  test "pg_order: :by_start has the same ends where no order can be told" do
    scenario = fn order ->
      %{
        name: "pg_readers_option",
        files: [@file_],
        clients: [
          alice: {Fix.PgReaders, :number, [{:pid, :bob}]},
          bob: {Fix.PgReaders, :bob, [{:pid, :alice}]}
        ],
        nodes: [left: [:alice], right: [:bob]],
        keep_alive: [:alice, :bob],
        bounds: %{max_spawns: 6},
        pg_order: order,
        checks: [:one_outcome]
      }
    end

    [any, by_start] =
      for o <- [:any, :by_start], do: Check.run(scenario.(o), one_outcome_trace: false)

    assert ends(any) == ends(by_start)
    assert any.stats.distinct == by_start.stats.distinct
  end
end
