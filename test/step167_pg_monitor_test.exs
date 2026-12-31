defmodule GlaPlus.Step167PgMonitorTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelCase, RealRuns, TwoNodes}
  alias Fix.PgMonitor
  @moduletag :tlc
  @moduletag timeout: 180_000
  @file_ "test/fixtures/pg_monitor.ex"

  setup_all do
    dir =
      Path.join(
        System.tmp_dir!(),
        "pg_monitor_#{System.pid()}_#{System.unique_integer([:positive])}"
      )

    on_exit(fn -> File.rm_rf!(dir) end)
    :ok = TwoNodes.compile(dir, [])
    :ok = ModelCase.write_fixture(dir, @file_)
    {:ok, dir: dir}
  end

  defp single(fun, spawns \\ 1) do
    Check.run(
      %{
        name: "pg_mon_#{fun}",
        files: [@file_],
        clients: [alice: {PgMonitor, fun, []}],
        keep_alive: [:alice],
        bounds: %{max_spawns: spawns},
        checks: [:one_outcome]
      },
      one_outcome_trace: false
    )
  end

  test "group and scope snapshots, selective demonitor and mailbox flush" do
    r = single(:local)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    actual = apply(PgMonitor, :local, [])
    assert actual == {true, if(System.otp_release() >= "29", do: :ok, else: false)}
    assert r.terminals == [%{alice: {:ok, actual}}]
  end

  test "a member that dies generates a leave when the scope hears of its death" do
    r = single(:member_dies, 2)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [%{alice: {:ok, []}}]
    assert apply(PgMonitor, :member_dies, []) == []
  end

  test "duplicate subscriptions are refused" do
    r = single(:duplicate)
    assert r.kind == :unsupported and r.reason =~ "duplicate pg", Check.format(r)
  end

  defp two(left, right, opts \\ []) do
    Check.run(
      Map.merge(
        %{
          name: "pg_mon_#{left}",
          files: [@file_],
          clients: [
            alice: {PgMonitor, left, [{:pid, :bob}]},
            bob: {PgMonitor, right, [{:pid, :alice}]}
          ],
          nodes: [left: [:alice], right: [:bob]],
          keep_alive: [:alice, :bob],
          bounds: %{max_spawns: 3},
          checks: [:one_outcome]
        },
        Map.new(opts)
      ),
      one_outcome_trace: false
    )
  end

  # what `n` runs on two nodes show
  defp real(dir, left, right, n) do
    for _ <- 1..n, uniq: true, do: RealRuns.two(dir, PgMonitor, left, right)
  end

  test "a remote member joins and leaves", %{dir: dir} do
    r = two(:watch, :join)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [%{alice: {:ok, :ok}, bob: {:ok, :ok}}]
    assert real(dir, :watch, :join, 1) == [{{:ok, :ok}, {:ok, :ok}}]
  end

  test "a wrong program, which reads the group before it subscribes, misses a join" do
    r = two(:watch_late, :join_once)
    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
  end

  # bob is in :red and :blue, and alice watches :red. All that is told of
  # his node comes in one update with a change of each group; she hears of
  # the one she watches.
  describe "one update with changes of two groups, one of them watched" do
    for {watch, ends} <- [
          watch_cut: [{{:ok, []}, {:ok, :joined}}],
          # (the node can stop before bob's function has returned)
          watch_stop: [
            {{:ok, []}, {:exit, :"$nodedown"}},
            {{:ok, []}, {:ok, :joined}}
          ],
          # the scope starts late and is told of both groups at once
          watch_found: [{{:ok, :snapshot}, {:ok, :joined}}, {{:ok, :told}, {:ok, :joined}}]
        ] do
      @tag :full
      test "#{watch}", %{dir: dir} do
        r = two(unquote(watch), :join_both)
        # (two ends are a counterexample to :one_outcome)
        assert r.exhaustive and
                 r.kind == unquote(if(length(ends) == 1, do: :pass, else: :counterexample)),
               Check.format(r)

        assert r.property in [nil, "one_outcome"], Check.format(r)
        ends = for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob})
        assert Enum.sort(Enum.uniq(ends)) == unquote(Macro.escape(ends))
        assert real(dir, unquote(watch), :join_both, 3) -- ends == []
      end
    end
  end

  # (it was refused; one message for each group, and which one comes first is
  # the order of a map: only the first is read here)
  @tag :full
  test "a process that leaves two groups in one update from another node", %{dir: dir} do
    r = two(:scope_cut, :join_both, bounds: %{max_spawns: 3, max_mailbox: 8})
    assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
    assert r.exhaustive, Check.format(r)
    ends = for t <- r.terminals, uniq: true, do: TwoNodes.norm({t.alice, t.bob})
    assert Enum.sort(ends) == [{{:ok, :blue}, {:ok, :joined}}, {{:ok, :red}, {:ok, :joined}}]
    assert real(dir, :scope_cut, :join_both, 3) -- ends == []
  end

  @tag :full
  test "two processes that join in one update from another node", %{dir: dir} do
    # One message with both processes. Bob's scope sends the join with the
    # list as it is when it knows alice's scope. When it does not yet, it
    # tells hers of all its members later, and up to OTP 28 it makes that
    # list from a map of its processes: in the order of their pids.
    r = two(:watch_two, :join_two)
    by_pid = System.otp_release() < "29"
    assert r.exhaustive and r.property == if(by_pid, do: "one_outcome"), Check.format(r)
    ends = for t <- r.terminals, uniq: true, do: {t.alice, t.bob}
    orders = if by_pid, do: [false, true], else: [true]
    assert Enum.sort(ends) == for(o <- orders, do: {{:ok, {2, o}}, {:ok, :ok}})

    assert real(dir, :watch_two_known, :join_two_known, 1) == [{{:ok, {2, true}}, {:ok, :ok}}]

    assert real(dir, :watch_two_late, :join_two_late, 1) == [
             {{:ok, {2, not by_pid}}, {:ok, :ok}}
           ]
  end
end
