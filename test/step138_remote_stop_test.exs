defmodule GlaPlus.Step138RemoteStopTest do
  @moduledoc """
  A stop request and its answer cross the link independently of the
  monitor that reports the server's death. Compare with real peers,
  including a supervisor stopping its children in reverse start order.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 300_000
  @fixture "test/fixtures/remote_stop.ex"

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_remote_stop_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@fixture])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp scenario(left, right) do
    %{
      name: "remote_stop_#{left}",
      files: [@fixture],
      nodes: [left: [:alice], right: [:bob]],
      clients: [
        alice: {Fix.RemoteStop, left, [{:pid, :bob}]},
        bob: {Fix.RemoteStop, right, [{:pid, :alice}]}
      ],
      keep_alive: [:alice, :bob],
      checks: [:one_outcome]
    }
  end

  defp outcomes(r), do: Enum.uniq(for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob}))

  defp same(dir, left, right, {a, b}, opts \\ []) do
    r = Check.run(Map.merge(scenario(left, right), Map.new(opts)))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    expected = {{:ok, a}, {:ok, b}}
    assert outcomes(r) == [expected]

    assert RealRuns.two(dir, Fix.RemoteStop, left, right, Keyword.take(opts, [:auto_connect])) ==
             expected
  end

  for {left, right, expected} <- [
        {:system, :serve, {:ok, :shutdown}},
        {:by_pid, :serve, {:ok, :shutdown}},
        {:by_name, :serve, {:ok, :shutdown}},
        {:nobody, :idle, {:noproc, :ok}}
      ] do
    @tag :full
    test "#{left} agrees with the nodes", %{dir: dir} do
      same(dir, unquote(left), unquote(right), unquote(Macro.escape(expected)))
    end
  end

  @tag :full
  test "the exit of sys:terminate/2 keeps its two arguments", %{dir: dir} do
    same(dir, :missing_system, :idle, {:noproc, :ok}, clock: :quiet, bounds: %{max_int: 5000})
  end

  @tag :full
  test "a stop cannot make a link with auto_connect off", %{dir: dir} do
    same(dir, :apart, :idle, {:down, :ok}, auto_connect: false)
  end

  test "the link goes during terminate, before or after the reply arrives", %{dir: dir} do
    r = Check.run(scenario(:lost, :cut))
    assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
    outcomes = outcomes(r)

    assert Enum.sort(outcomes) == [
             {{:ok, :after_reply}, {:ok, :shutdown}},
             {{:ok, :before_reply}, {:ok, :shutdown}}
           ]

    assert RealRuns.two(dir, Fix.RemoteStop, :lost, :cut) in outcomes
  end

  # (a stop within 1200 ms, on real nodes too)
  @tag :full
  @tag timing: :full
  test "waiting for the acknowledgement and the exit share one timeout", %{dir: dir} do
    same(dir, :shared_timeout, :slow, {:timeout, :shutdown},
      clock: :quiet,
      bounds: %{max_int: 2000}
    )
  end

  @tag :full
  test "a timeout closes the reply alias but leaves the stop request in the mailbox", %{dir: dir} do
    same(dir, :timeout, :blocked, {:timeout, :shutdown}, clock: :quiet, bounds: %{max_int: 100})
  end

  # proc_lib:stop/3 has `exit:{Reason, {sys, terminate, _}} -> StopTimeout(Timeout)`
  # from OTP 28 on, and not in OTP 27 (27.3.4.6).
  @unanswered if String.to_integer(System.otp_release()) >= 28,
                do: :ok,
                else: :sys_terminate_exit

  @tag :full
  test "a server that ends with the stop's reason before answering it, on another node",
       %{dir: dir} do
    same(dir, :stop_dying, :dying, {@unanswered, :shutdown},
      clock: :quiet,
      bounds: %{max_int: 500}
    )
  end

  @tag :full
  test "a server that ends with the stop's reason before answering it, on the caller's node",
       %{dir: dir} do
    same(dir, :stop_dying_here, :idle, {@unanswered, :ok},
      clock: :quiet,
      bounds: %{max_int: 500, max_spawns: 1}
    )
  end

  @tag :full
  test "an acknowledgement to a closed alias still makes the link again", %{dir: dir} do
    opts = [clock: :quiet, bounds: %{max_int: 1000, max_spawns: 1}]
    same(dir, :give_up_and_cut, :late_ack, {{:timeout, true}, :shutdown}, opts)
    # (and nothing makes it when the server does not get to the request)
    same(
      dir,
      :give_up_and_cut,
      :no_ack,
      {{:timeout, false}, :killed},
      opts ++ [expect_exit: [spawned1: :killed]]
    )
  end

  # sys:get_state/2 is a gen:call: the server's answer goes to the alias
  # of the request, and a send to another node dials whether or not that
  # alias is still one.
  test "the answer of a :sys.get_state that timed out still makes the link again", %{dir: dir} do
    s =
      Map.merge(scenario(:ask, :serve), %{
        name: "remote_state_late",
        clients: [
          alice: {Fix.RemoteStop.State, :ask, [{:pid, :bob}]},
          bob: {Fix.RemoteStop.State, :serve, [{:pid, :alice}]}
        ],
        clock: :quiet,
        bounds: %{max_int: 1000, max_spawns: 1}
      })

    r = Check.run(s)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    expected = {{:ok, {:timeout, true}}, {:ok, :ok}}
    assert outcomes(r) == [expected]
    assert RealRuns.two(dir, Fix.RemoteStop.State, :ask, :serve) == expected
  end

  @tag :full
  test "remote stop falls back to the steps apart" do
    r = Check.run(Map.put(scenario(:by_pid, :serve), :node_steps, :together))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.stats.node_steps_first.why == "GlaNodeStepsOk"
  end

  defp tree(mode, caller \\ :stop) do
    alias Fix.RemoteStop.Tree

    law =
      if mode == :forward do
        GlaPlus.Laws.clean_handoff({Tree, :issued}, {Tree, :completed}, {Tree, :received})
      else
        GlaPlus.Laws.clean_handoff({Tree, :accepted}, {Tree, :completed}, {Tree, :saved})
      end

    s =
      Map.merge(scenario(mode, :serve), %{
        name: "remote_tree_#{mode}_#{caller}",
        checks: if(caller == :halt, do: [], else: [:one_outcome]),
        clients: [alice: {Tree, caller, [{:pid, :bob}]}, bob: {Tree, mode, [{:pid, :alice}]}],
        clock: :quiet,
        timer_budgets: %{idle: 0},
        bounds: %{max_mailbox: 6, min_int: -100, max_int: 5000, max_spawns: 3},
        expect_exit: if(mode == :brutal, do: [spawned3: :killed], else: []),
        finally: [law]
      })

    Check.run(s)
  end

  @tag :full
  test "a supervisor waits for a worker to hand off a job before stopping the sink", %{dir: dir} do
    alias Fix.RemoteStop.Tree
    r = tree(:serve)
    assert r.kind == :pass and r.exhaustive, Check.format(r)

    assert outcomes(r) == [{{:ok, [:job]}, {:ok, [:job]}}]

    assert RealRuns.two(dir, Tree, :stop, :serve) == {{:ok, [:job]}, {:ok, [:job]}}
  end

  @tag :full
  test "brutal kill skips the handoff", %{dir: dir} do
    r = tree(:brutal)

    assert r.kind == :counterexample and r.property == "GlaPlus.Laws.Distributed.clean_handoff/4",
           Check.format(r)

    assert RealRuns.two(dir, Fix.RemoteStop.Tree, :stop, :brutal) == {{:ok, [:job]}, {:ok, []}}
  end

  @tag :full
  test "a supervisor's exit does not guarantee delivery of its child's last message", %{dir: dir} do
    r = tree(:forward, :halt)

    assert r.kind == :counterexample and r.property == "GlaPlus.Laws.Distributed.clean_handoff/4",
           Check.format(r)

    r = tree(:forward, :drain)
    assert r.kind == :pass and r.exhaustive, Check.format(r)

    assert RealRuns.two(dir, Fix.RemoteStop.Tree, :drain, :forward) ==
             {{:ok, {[:job], [:job]}}, {:exit, :"$nodedown"}}
  end
end
