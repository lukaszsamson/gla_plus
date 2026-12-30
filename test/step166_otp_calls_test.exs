defmodule GlaPlus.Step166OtpCallsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, TwoNodes}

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
      assert RealRuns.two(dir, Fix.OtpCalls, unquote(function), :idle) == expected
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
    assert RealRuns.two(dir, Fix.OtpCalls, :abcast, :receive_cast) == {{:ok, :abcast}, {:ok, :hi}}
  end

  # what OTP takes and what it refuses late: the model has the outcomes
  # that two nodes show
  describe "arguments" do
    for {function, expected} <- [
          # (the node before the bad one has been sent the request)
          erl_abcast_no_atom: [{:error, :function_clause}],
          abcast_no_atom: [:abcast],
          cast_arity: [{:ok, :ok}],
          cast_no_function: [:ok],
          cast_no_node: [{:error, {:erpc, :badarg}}],
          spawn_atom: [{:error, :badarg}],
          # (the monitor comes before or after the end)
          spawn_arity: [{true, :badarity}, {true, :noproc}],
          spawn_no_function: [{true, :badfun}, {true, :noproc}],
          spawn_here: [{true, :badfun}, {true, :noproc}]
        ] do
      if function not in [:cast_no_node], do: @tag(:full)

      test "#{function}", %{dir: dir} do
        {other, bob} =
          if unquote(function in [:erl_abcast_no_atom, :abcast_no_atom]),
            do: {:receive_cast, :hi},
            else: {:idle, :ok}

        expected = for e <- unquote(Macro.escape(expected)), do: {{:ok, e}, {:ok, bob}}

        # (the process on the other node ends with an error, as it does there)
        r =
          Check.run(Map.put(scenario(unquote(function), other), :skip_generic, ["NoCrash"]))

        ends = Enum.uniq(for t <- r.terminals || [], do: TwoNodes.norm({t.alice, t.bob}))
        assert Enum.sort(ends) == expected, Check.format(r)

        for _ <- 1..2 do
          assert RealRuns.two(dir, Fix.OtpCalls, unquote(function), other) in expected
        end
      end
    end

    @tag :full
    test "a function of the wrong arity ends the worker of a cast and the spawned process" do
      for function <- [:cast_arity, :spawn_arity] do
        r = Check.run(scenario(function, :idle))
        assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
      end
    end
  end

  # programs with a mistake: the check finds it
  describe "a wrong program" do
    test "that takes the answers of a collection to come in the order of the requests" do
      r = Check.run(scenario(:in_order, :idle))
      assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
    end

    @tag :full
    test "that broadcasts before the other node has the name" do
      r = Check.run(scenario(:early_abcast, :late_sink))
      assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
    end

    @tag :full
    test "that takes a process of Node.spawn to send before its parent", %{dir: dir} do
      r = Check.run(scenario(:spawn_then_send, :two_messages))
      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
      ends = for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob})

      assert Enum.sort(Enum.uniq(ends)) ==
               for(
                 order <- [{:parent, :spawned}, {:spawned, :parent}],
                 do: {{:ok, :ok}, {:ok, order}}
               )

      assert RealRuns.two(dir, Fix.OtpCalls, :spawn_then_send, :two_messages) in ends
    end
  end

  test "the assumptions say what a remote spawn is, and not that it is an :erpc call" do
    r = Check.run(scenario(:remote, :idle))
    assert Enum.any?(r.assumptions, &(&1 =~ "Node.spawn on another node"))
    refute Enum.any?(r.assumptions, &(&1 =~ ":erpc workers"))
    r = Check.run(scenario(:rpc, :idle))
    assert Enum.any?(r.assumptions, &(&1 =~ ":erpc workers"))
    refute Enum.any?(r.assumptions, &(&1 =~ "Node.spawn"))
  end
end
