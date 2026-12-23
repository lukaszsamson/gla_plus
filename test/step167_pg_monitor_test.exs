defmodule GlaPlus.Step167PgMonitorTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, TwoNodes}
  alias Fix.PgMonitor
  @moduletag :tlc
  @moduletag timeout: 180_000
  @file_ "test/fixtures/pg_monitor.ex"

  setup_all do
    Code.compile_file(@file_)
    :ok
  end

  defp single(fun, spawns \\ 1) do
    Check.run(%{
      name: "pg_mon_#{fun}",
      files: [@file_],
      clients: [alice: {PgMonitor, fun, []}],
      keep_alive: [:alice],
      bounds: %{max_spawns: spawns},
      checks: [:one_outcome]
    })
  end

  @tag :full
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

  @tag :full
  test "a remote member joins and leaves" do
    r =
      Check.run(%{
        name: "pg_mon_remote",
        files: [@file_],
        clients: [
          alice: {PgMonitor, :watch, [{:pid, :bob}]},
          bob: {PgMonitor, :join, [{:pid, :alice}]}
        ],
        nodes: [left: [:alice], right: [:bob]],
        keep_alive: [:alice, :bob],
        bounds: %{max_spawns: 2},
        checks: [:one_outcome]
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [%{alice: {:ok, :ok}, bob: {:ok, :ok}}]
    dir = Path.join(System.tmp_dir!(), "pg_monitor_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    TwoNodes.compile(dir, [@file_])
    assert TwoNodes.run(dir, PgMonitor, :watch, :join) == {{:ok, :ok}, {:ok, :ok}}
  end
end
