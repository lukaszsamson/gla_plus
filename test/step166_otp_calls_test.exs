defmodule GlaPlus.Step166OtpCallsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 180_000
  @fixture "test/fixtures/otp_calls.ex"

  setup_all do
    dir =
      Path.join(
        System.tmp_dir!(),
        "gla_otp_calls_#{System.pid()}_#{System.unique_integer([:positive])}"
      )

    :ok = TwoNodes.compile(dir, [@fixture])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp scenario(left, right) do
    %{
      name: "otp_calls_#{left}",
      files: [@fixture],
      nodes: [left: [:alice], right: [:bob]],
      clients: [
        alice: {Fix.OtpCalls, left, [{:pid, :bob}]},
        bob: {Fix.OtpCalls, right, [{:pid, :alice}]}
      ],
      keep_alive: [:alice, :bob],
      checks: [:one_outcome, :no_stray_messages, :no_leftover_monitors],
      bounds: %{max_spawns: 2, max_stack: 32}
    }
  end

  for {function, expected} <- [
        collection: {2, %{local: :left, remote: :right}, :no_request},
        timeout: :timeout,
        checked: :right,
        rejected: {:rejected, :label, 0},
        rpc: :right,
        rpc_throw: :rejected,
        rpc_exit: {:badrpc, {:EXIT, :boom}},
        rpc_multi: {[:left, :right], []},
        rpc_async: {:right, {:value, {:badrpc, {:EXIT, :boom}}}},
        rpc_cast: :right,
        remote: :right,
        remote_mfa: :right
      ] do
    if function not in [:rpc_cast], do: @tag(:full)

    test "#{function}", %{dir: dir} do
      r = Check.run(scenario(unquote(function), :idle))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      expected = {{:ok, unquote(Macro.escape(expected))}, {:ok, :ok}}
      assert Enum.uniq(for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob})) == [expected]
      assert TwoNodes.run(dir, Fix.OtpCalls, unquote(function), :idle) == expected
    end
  end

  for operation <- [:cut, :halt] do
    if operation not in [:halt], do: @tag(:full)

    test "remote spawn refuses #{operation}" do
      r = Check.run(scenario(unquote(operation), :idle))
      assert r.kind == :unsupported and r.reason =~ "stable connection", Check.format(r)
    end
  end

  test "assuming an RPC succeeded can crash the caller" do
    r = Check.run(scenario(:forget_failure, :idle))
    assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
  end

  @tag :full
  test "abcast delivers a gen_server cast", %{dir: dir} do
    r = Check.run(scenario(:abcast, :receive_cast))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert [%{alice: {:ok, :abcast}, bob: {:ok, :hi}}] = r.terminals
    assert TwoNodes.run(dir, Fix.OtpCalls, :abcast, :receive_cast) == {{:ok, :abcast}, {:ok, :hi}}
  end
end
