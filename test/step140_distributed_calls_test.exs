defmodule GlaPlus.Step140DistributedCallsTest do
  @moduledoc """
  Distributed calls compared with the same program on two peers.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 300_000
  @fixture "test/fixtures/distributed_calls.ex"

  setup_all do
    dir =
      Path.join(System.tmp_dir!(), "gla_distributed_calls_#{System.unique_integer([:positive])}")

    :ok = TwoNodes.compile(dir, [@fixture])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp scenario(left, right) do
    %{
      name: "distributed_calls_#{left}",
      files: [@fixture],
      nodes: [left: [:alice], right: [:bob]],
      clients: [
        alice: {Fix.DistributedCalls, left, [{:pid, :bob}]},
        bob: {Fix.DistributedCalls, right, [{:pid, :alice}]}
      ],
      keep_alive: [:alice, :bob],
      checks: [:one_outcome, :no_stray_messages, :no_leftover_monitors, :no_leftover_timers]
    }
  end

  defp outcomes(r), do: Enum.uniq(for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob}))

  defp same(dir, left, right, {a, b}, opts \\ []) do
    r = Check.run(Map.merge(scenario(left, right), Map.new(opts)))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    expected = {{:ok, a}, {:ok, b}}
    assert outcomes(r) == [expected]

    assert TwoNodes.run(
             dir,
             Fix.DistributedCalls,
             left,
             right,
             Keyword.take(opts, [:auto_connect])
           ) ==
             expected
  end

  for {function, expected} <- [
        remote: {:right, :left, :left, false},
        local: {:left, :left, :left, true},
        closure: {:right, false},
        async_request: :right,
        checked: {:response, {:right, :left, :left, false}},
        mixed: [throw: :no, ok: :yes],
        many: [ok: {:right, :left, :left, false}, ok: {:left, :left, :left, true}],
        thrown: :rejected,
        raised: :broken,
        fail: :failed,
        cut: :noconnection,
        cast: :right
      ] do
    test ":erpc #{function}", %{dir: dir} do
      same(dir, unquote(function), :idle, {unquote(Macro.escape(expected)), :ok})
    end
  end

  test "a multicall keeps a completed result when the other worker times out", %{dir: dir} do
    same(dir, :deadline, :idle, {[ok: :yes, error: {:erpc, :timeout}], :ok},
      clock: :quiet,
      bounds: %{max_int: 100}
    )
  end

  test "halting the destination before or after the spawn reports noconnection", %{dir: dir} do
    r = Check.run(scenario(:stopped, :park))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    expected = {{:ok, :noconnection}, {:exit, :"$nodedown"}}
    assert outcomes(r) == [expected]
    assert TwoNodes.run(dir, Fix.DistributedCalls, :stopped, :park) == expected
  end

  test "the request follows the monitor over a connection being established", %{dir: dir} do
    same(dir, :reconnect, :serve, {{[right: :right], []}, :ok})
  end

  test "a disconnected name is a bad node", %{dir: dir} do
    same(dir, :disconnected, :idle, {{[], [:right]}, :ok}, auto_connect: false)
  end

  test "the first server can wait for the second request", %{dir: dir} do
    same(dir, :barrier, :serve, {{[left: false, right: true], []}, :ok}, bounds: %{max_spawns: 2})
  end

  if String.to_integer(System.otp_release()) >= 28 do
    test "always_spawn forces a local worker", %{dir: dir} do
      same(dir, :forced, :idle, {false, :ok})
    end
  end

  test "a finite local call starts a worker", %{dir: dir} do
    same(dir, :local_worker, :idle, {false, :ok}, clock: :quiet, bounds: %{max_int: 100})
  end

  test ":erpc to a disconnected peer", %{dir: dir} do
    same(dir, :apart, :idle, {:noconnection, :ok}, auto_connect: false)
  end

  test "the worker continues after the caller times out", %{dir: dir} do
    same(dir, :late, :idle, {:late, :ok}, clock: :quiet, bounds: %{max_int: 100})
  end

  test "replies keep the requested order", %{dir: dir} do
    same(dir, :both, :serve, {{[right: :right, left: :left], []}, :ok}, bounds: %{max_spawns: 2})
  end

  test "the default nodes include the missing local server", %{dir: dir} do
    same(dir, :partial, :serve, {{[right: :right], [:left]}, :ok}, bounds: %{max_spawns: 1})
  end

  test "a missing name is a bad node", %{dir: dir} do
    same(dir, :missing, :idle, {{[], [:right]}, :ok})
  end

  test "timeout closes the reply alias", %{dir: dir} do
    same(dir, :timeout, :serve, {{{[], [:right]}, :right}, :ok},
      clock: :quiet,
      bounds: %{max_spawns: 1, max_int: 100, max_timer_fires: 1}
    )
  end
end
