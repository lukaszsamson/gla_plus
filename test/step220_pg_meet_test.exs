defmodule GlaPlus.Step220PgMeetTest do
  @moduledoc """
  What a scope of `:pg` is told between the two messages with which it meets
  another one (docs/STEP41.md, step 220), and several members that leave a
  group in one update.

  On real nodes the moment is held: bob's scope takes the genuine `discover`
  of alice's out of its mailbox (`:sys.replace_state/2`) and gets it again
  later. That it happens without that is in STEP41.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, ModelCase, RealRuns, Replay, ThreeNodes, TwoNodes}
  @moduletag :tlc
  @moduletag timeout: 300_000
  @file_ "test/fixtures/pg_meet.ex"
  @old System.otp_release() < "29"

  setup_all do
    id = "#{System.pid()}_#{System.unique_integer([:positive])}"
    dir = Path.join(System.tmp_dir!(), "pg_meet_#{id}")
    on_exit(fn -> File.rm_rf!(dir) end)
    :ok = TwoNodes.compile(dir, [])
    :ok = ThreeNodes.compile(dir, [])
    :ok = ModelCase.write_fixture(dir, @file_)
    {:ok, dir: dir}
  end

  # (allow_crash: on OTP 27 and 28 the scope itself can end)
  defp model(left, right, options \\ %{checks: [:one_outcome], allow_crash: true}),
    do: Check.run(scenario(left, right, options), one_outcome_trace: false)

  defp scenario(left, right, options) do
    %{
      name: "pg_meet_#{left}_#{right}",
      files: [@file_],
      clients: [
        alice: {Fix.PgMeet, left, [{:pid, :bob}]},
        bob: {Fix.PgMeet, right, [{:pid, :alice}]}
      ],
      nodes: [left: [:alice], right: [:bob]],
      keep_alive: [:alice, :bob],
      bounds: %{max_spawns: 5, max_mailbox: 10}
    }
    |> Map.merge(options)
  end

  # what alice has at each end of the model (bob's function returns)
  defp ends(r) do
    # (a scope that the program kills: no end counts as a success)
    if r.kind == :inconclusive,
      do: assert(r.reason =~ "vacuous", Check.format(r)),
      else: assert(r.exhaustive and r.property in [nil, "one_outcome"], Check.format(r))

    for(%{alice: {:ok, a}, bob: {:ok, _}} = _ <- all(r), uniq: true, do: a) |> Enum.sort()
  end

  defp all(r) do
    assert Enum.all?(r.terminals, &match?(%{alice: {:ok, _}, bob: {:ok, _}}, &1)), Check.format(r)
    r.terminals
  end

  defp real(dir, left, right) do
    {{:ok, a}, {:ok, _}} = RealRuns.two(dir, Fix.PgMeet, left, right)
    a
  end

  # {alice's function, bob's, what real nodes do and what the model has beside
  #  it on OTP 27 and 28, the same on OTP 29}
  j = fn list -> {:join, list} end
  l = fn list -> {:leave, list} end
  ended = {:badkey, :red}
  cut_old = [[j.([1])], [j.([1, 0])], [j.([0, 1])], [j.([0]), j.([1])]]

  @cases [
    # 0 has joined, and 1 joins between the two messages. OTP 27 and 28 never
    # tell of 0; 29 tells of it after 1.
    {:watch, :join_one, {[j.([1])], [1, 0]},
     [
       {[j.([1])], [0, 1]},
       {[j.([0, 1])], [0, 1]},
       {[j.([1, 0])], [1, 0]},
       {[j.([0]), j.([1])], [0, 1]},
       {[j.([0]), j.([1])], [1, 0]}
     ], {[j.([1]), j.([0])], [0, 1]}, [{[j.([1, 0])], [1, 0]}, {[j.([0]), j.([1])], [1, 0]}]},
    # two of them in one call
    {:watch, :join_list, {[j.([1, 2])], [2, 1, 0]},
     for(o <- [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1]], do: {[j.([1, 2])], o}) ++
       for(
         o <- [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]],
         told <- [[j.(o)], [j.([0]), j.([1, 2])]],
         do: {told, o}
       ), {[j.([1, 2]), j.([0])], [0, 1, 2]},
     [{[j.([1, 2, 0])], [1, 2, 0]}, {[j.([0]), j.([1, 2])], [1, 2, 0]}]},
    # a join of another group in between: 0 is told of
    {:watch, :join_other, {[j.([0])], [0]}, [], {[j.([0])], [0]}, []},
    # 0 leaves in between. Her scope has no such group of his: it ends (27,
    # 28), or tells of one who leaves and never came, and keeps the group (29)
    {:watch_groups, :leave_one, {[], ended, []}, [{[], [], []}, {[j.([0]), l.([0])], [], []}],
     {[l.([0])], [], [:red]}, [{[], [], []}, {[j.([0]), l.([0])], [], []}]},
    {:watch_groups, :dies, {[], ended, []}, [{[], [], []}, {[j.([0]), l.([0])], [], []}],
     {[l.([0])], [], [:red]}, [{[], [], []}, {[j.([0]), l.([0])], [], []}]},
    {:watch_groups, :leave_and_join, {[], ended, []},
     [{[j.([0])], [0], [:red]}, {[j.([0]), l.([0]), j.([0])], [0], [:red]}],
     {[l.([0]), j.([0])], [0], [:red]},
     [{[j.([0])], [0], [:red]}, {[j.([0]), l.([0]), j.([0])], [0], [:red]}]},
    # ... and she has the group herself: the leave is told on every release
    {:watch_with_mine, :leave_one, {[l.([0])], ended},
     [{[], [:mine]}, {[j.([0]), l.([0])], [:mine]}], {[l.([0])], [:mine]},
     [{[], [:mine]}, {[j.([0]), l.([0])], [:mine]}]},
    # 1 joins and 0 or 1 leaves again, all in between
    {:watch, :join_and_leave_first, {[j.([1]), l.([0])], [1]},
     [
       {[], ended},
       {[j.([1])], [1]},
       {[j.([0, 1]), l.([0])], [1]},
       {[j.([1, 0]), l.([0])], [1]},
       {[j.([0]), j.([1]), l.([0])], [1]}
     ], {[j.([1]), l.([0])], [1]},
     [
       {[j.([1])], [1]},
       {[j.([1, 0]), l.([0])], [1]},
       {[l.([0]), j.([1])], [1]},
       {[j.([0]), j.([1]), l.([0])], [1]},
       {[j.([1]), j.([0]), l.([0])], [1]}
     ]},
    {:watch, :join_and_leave_it, {[j.([1]), l.([1]), j.([0])], [0]},
     [
       {[], ended},
       {[j.([0])], [0]},
       {[j.([0, 1]), l.([1])], [0]},
       {[j.([1, 0]), l.([1])], [0]},
       {[j.([1]), l.([1])], [0]},
       {[j.([0]), j.([1]), l.([1])], [0]}
     ], {[j.([1]), l.([1]), j.([0])], [0]},
     [
       {[j.([0])], [0]},
       {[j.([1, 0]), l.([1])], [0]},
       {[l.([1]), j.([0])], [0]},
       {[j.([0]), j.([1]), l.([1])], [0]},
       {[j.([1]), j.([0]), l.([1])], [0]}
     ]},
    # the snapshot of a monitor that comes later has both
    {:watch_again, :join_one, {[j.([1])], 2},
     for(t <- [[j.([0, 1])], [j.([1, 0])], [j.([0]), j.([1])]], do: {t, 2}),
     {[j.([1]), j.([0])], 2}, for(t <- [[j.([1, 0])], [j.([0]), j.([1])]], do: {t, 2})},
    # without a monitor: what she reads
    {:read, :join_unread, [1], [[0], [0, 1], [1, 0]], [1], [[0], [0, 1], [1, 0]]},
    {:read_other, :join_other_unread, 0, [1], 0, [1]},
    # she joins when she has heard of 0, and he joins 1 when he has heard of
    # her: 1 cannot come between the two messages any more
    {:watch_and_join, :join_known, {[0], [j.([1])]}, [], {[0], [j.([1])]}, []},
    # a list that leaves: as the call has it, with one who was no member
    {:watch_leave, :leave_list, [l.([2, 0, 1])], [], [l.([2, 0, 1])], []},
    # the link ends: in the order of the group (27, 28), of his scope (29)
    {:cut, :join_one, {[j.([1])], [1, 0]},
     (for(t <- cut_old, t != [j.([1, 0])], o <- [[0, 1], [1, 0]], do: {t, o}) ++
        [{[j.([1, 0])], [1, 0]}]) --
       [{[j.([1])], [1, 0]}, {[j.([0, 1])], [1, 0]}], {[j.([1]), j.([0])], [1, 0]},
     [{[j.([1, 0])], [1, 0]}, {[j.([0]), j.([1])], [1, 0]}]},
    {:scope_cut, :two_groups, {true, [blue: [1], red: [1, 0]]},
     [{true, [blue: [1], red: [0, 1]]}, {false, [blue: [1], red: [1, 0]]}],
     {true, [blue: [1], red: [0, 1]]}, []},
    # his scope starts again; the link is made again
    {:watch_restart, :restarts, [j.([0]), l.([0]), j.([1])], [], [j.([0]), l.([0]), j.([1])], []},
    {:watch_relink, :relinks, [j.([0]), l.([0]), j.([1, 0])], [[j.([0]), l.([0]), j.([0, 1])]],
     [j.([0]), l.([0]), j.([1, 0])], []}
  ]

  for {left, right, beam_old, others_old, beam_new, others_new} <- @cases do
    @tag :full
    test "#{left} and #{right}: the model has what the nodes do", %{dir: dir} do
      {beam, others} =
        if @old,
          do: unquote(Macro.escape({beam_old, others_old})),
          else: unquote(Macro.escape({beam_new, others_new}))

      assert real(dir, unquote(left), unquote(right)) == beam
      assert ends(model(unquote(left), unquote(right))) == Enum.sort([beam | others])
    end
  end

  # (the order in which a scope takes the groups of an answer is that of a map)
  @tag :full
  test "a monitor of the scope, two groups", %{dir: dir} do
    ends = ends(model(:watch_scope, :join_both_groups))
    red = fn who -> {:join, :red, who} end
    blue = {:join, :blue, [0]}

    lost =
      if @old,
        do: [red.([1]), blue],
        else: [red.([1]), red.([0]), blue]

    # OTP 27 and 28: 1 in :red is told of, 0 in :blue, and 0 in :red never
    assert Enum.sort(real(dir, :watch_scope, :join_both_groups)) == Enum.sort(lost)
    assert real(dir, :watch_scope, :join_both_groups) in ends
    assert lost in ends
    assert length(ends) == if(@old, do: 8, else: 7)
  end

  @tag :full
  test "the other scope ends after such a meeting", %{dir: dir} do
    # as with a link that ends
    beam = if @old, do: {[join: [1]], [1, 0]}, else: {[join: [1], join: [0]], [1, 0]}
    assert real(dir, :stopped, :join_and_stop) == beam
    ends = ends(model(:stopped, :join_and_stop))
    assert beam in ends and length(ends) == if(@old, do: 6, else: 3)
  end

  # It passed, exhaustive, on every release.
  test "the first join told has the first member: not always" do
    first = [finally: [Laws.result_in(:alice, [{:ok, true}])]]
    r = model(:first_is_first, :join_untold, Map.new(first))
    assert r.kind == :counterexample and r.property =~ "result_in", Check.format(r)
  end

  @tag :full
  test "the first join told has the first member: real nodes", %{dir: dir} do
    assert real(dir, :first_is_first, :join_untold) == false
  end

  @tag :full
  test "the replay of such a trace says that it cannot hold the scopes" do
    s = scenario(:read_other, :join_other_unread, %{})
    s = Map.put(s, :finally, [Laws.result_in(:alice, [{:ok, 1}])])
    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)

    assert_raise ArgumentError, ~r/between the two messages with which it meets/, fn ->
      Replay.script(r, s)
    end
  end

  # Real nodes only. Bob's scope has met carol's and not alice's when 1 joins.
  @tag :full
  test "three nodes: each pair of scopes meets by itself", %{dir: dir} do
    alice = if @old, do: {[join: [1]], [1, 0]}, else: {[join: [1], join: [0]], [0, 1]}

    assert {{:ok, ^alice}, {:ok, :ok}, {:ok, [join: [0], join: [1]]}} =
             RealRuns.three(dir, Fix.PgMeet, [:third_alice, :third_bob, :third_carol])
  end
end
