defmodule GlaPlus.Step139ReplayStopTest do
  @moduledoc """
  The caller uses the real OTP stop. Replay controls the request,
  the acknowledgement and the DOWN on the connection separately.

  Set `GLA_REPLAY_RUNS` to run each script more than once.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: timeout(600_000)

  @file_ "test/fixtures/remote_stop.ex"
  @fix Fix.RemoteStop

  defp pair(mod, left, right, law) do
    %{
      name: "replay_stop_#{left}_#{right}",
      files: [@file_],
      nodes: [left: [:alice], right: [:bob]],
      keep_alive: [:alice, :bob],
      clients: [alice: {mod, left, [{:pid, :bob}]}, bob: {mod, right, [{:pid, :alice}]}],
      finally: [law]
    }
  end

  defp script(scenario) do
    scenario = Scenario.new(scenario)
    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)
    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario))
    Path.expand(path)
  end

  for {left, right, value} <- [
        {:by_pid, :serve, :ok},
        {:by_name, :serve, :ok},
        {:reconnect, :serve, :ok},
        {:system, :serve, :ok},
        {:nobody, :idle, :noproc},
        {:lost, :cut, :after_reply},
        {:lost, :cut, :before_reply}
      ] do
    @tag :full
    test "#{left} returns #{value}" do
      pair(@fix, unquote(left), unquote(right), {@fix, :not_this, [:alice, unquote(value)]})
      |> script()
      |> reproduced()
    end
  end

  @tag :full
  test "a stop after disconnect with no automatic connection" do
    path =
      pair(@fix, :apart, :idle, {@fix, :not_this, [:alice, :down]})
      |> Map.put(:auto_connect, false)
      |> script()

    out = reproduced(path)
    assert out =~ "alice: {:ok, :down}"

    # OTP has taken the DOWNs before the script can see them, and it says so
    assert out =~ ~r/only the exit reason of alice was observed, :nodedown/

    assert out =~
             ~r/^TRACE MATCHED: .*\(of step \d+ only the exit reason of the caller was observed\)$/m

    down = inspect({:DOWN, :"$ref", :process, {:"$pid", :bob}, :noconnection})

    wrong =
      change(
        path,
        "wrong_down.exs",
        "], " <> down,
        "], " <> String.replace(down, ":noconnection", ":noproc")
      )

    could_not(wrong, ~r/alice, disconnected stop/)

    fewer = change(path, "fewer.exs", "[" <> down <> "], " <> down, "[], " <> down)
    could_not(fewer, ~r/alice, disconnected stop/)

    not_reproduced(change(path, "end.exs", "alice: {:ok, :down}", "alice: {:ok, :ok}"))
  end

  @tag :full
  test "a disconnected :sys.terminate has just the request monitor" do
    pair(@fix, :apart_system, :idle, {@fix, :not_this, [:alice, :down]})
    |> Map.put(:auto_connect, false)
    |> script()
    |> reproduced()
  end

  defp tree(mode, caller \\ :stop) do
    alias Fix.RemoteStop.Tree

    law =
      case mode do
        :forward when caller == :drain ->
          {@fix, :not_this, [:alice, {[:job], [:job]}]}

        :forward ->
          GlaPlus.Laws.clean_handoff({Tree, :issued}, {Tree, :completed}, {Tree, :received})

        :brutal ->
          GlaPlus.Laws.clean_handoff({Tree, :accepted}, {Tree, :completed}, {Tree, :saved})

        mode when mode in [:serve, :named] ->
          {@fix, :not_this, [:alice, [:job]]}
      end

    pair(Tree, caller, mode, law)
    |> Map.merge(%{
      clock: :quiet,
      timer_budgets: %{idle: 0},
      bounds: %{max_mailbox: 6, min_int: -100, max_int: 5000, max_spawns: 3},
      expect_exit: if(mode == :brutal, do: [spawned3: :killed], else: [])
    })
    |> script()
  end

  defp tree_scenario(mode, more) do
    pair(Fix.RemoteStop.Tree, :stop, mode, {@fix, :not_this, [:alice, [:job]]})
    |> Map.merge(%{
      clock: :quiet,
      timer_budgets: %{idle: 0},
      bounds: %{max_mailbox: 6, min_int: -100, max_int: 5000, max_spawns: 3}
    })
    |> Map.merge(Map.new(more))
  end

  describe "controls" do
    @tag :full
    test "a remote stop: another program, another end, an order no connection has" do
      path = script(pair(@fix, :by_pid, :serve, {@fix, :not_this, [:alice, :ok]}))
      text = "({:ready, worker} -> GenServer.stop(worker, :shutdown))"
      dir = changed_program(path, @file_, text, String.replace(text, ":shutdown", ":normal"))
      could_not(path, ~r/alice, stop: .*:normal\], not .*:shutdown\]/, dir)
      not_reproduced(change(path, "ends.exs", "alice: {:ok, :ok}", "alice: {:ok, :no}"))
      # the DOWN of the server before the answer that was sent before it
      mail = {~r/\[alice\] receives a mail signal/, 2}
      bad = swap(path, "order.exs", mail, ~r/\[alice\] receives a down signal/)
      could_not(bad, ~r/cannot arrive: .* is ahead of it on the connection/)
    end

    @tag :full
    @tag timing: :full
    test "the shutdown of a supervisor: a child that is killed, another end" do
      path = script(tree_scenario(:serve, []))
      text = "def serve(alice), do: tree(alice, 5000, self())"
      dir = changed_program(path, @file_, text, String.replace(text, "5000", ":brutal_kill"))
      could_not(path, ~r//, dir)
      not_reproduced(change(path, "ends.exs", "bob: {:ok, [:job]}", "bob: {:ok, []}"))
    end
  end

  # proc_lib:stop/3 of OTP 28 takes the end of the server with the stop's
  # reason for the stop's success; that of OTP 27 exits with what
  # sys:terminate/3 exited with. The model follows the release it runs on,
  # and so do the nodes of the script. Both DOWNs are there when the
  # caller takes the first: it takes the second in the same run.
  describe "a server that ends with the stop's reason before it answers the stop" do
    @controls "test/fixtures/replay_controls.ex"
    @c Fix.ReplayControls
    @unanswered if String.to_integer(System.otp_release()) >= 28,
                  do: :ok,
                  else: :sys_terminate_exit

    defp dying(value) do
      pair(@c, :stop_dying, :dying, {@c, :not_this, [:alice, value]})
      |> Map.merge(%{files: [@controls], allow_crash: true, bounds: %{max_spawns: 1}})
    end

    @tag :full
    test "the caller gets what this release of OTP gives" do
      path = script(dying(@unanswered))
      assert reproduced(path) =~ "alice: {:ok, #{inspect(@unanswered)}}"
      other = if @unanswered == :ok, do: :sys_terminate_exit, else: :ok

      not_reproduced(
        change(
          path,
          "ends.exs",
          "alice: {:ok, #{inspect(@unanswered)}}",
          "alice: {:ok, #{inspect(other)}}"
        )
      )
    end

    test "and the model has no run with what the other release gives" do
      other = if @unanswered == :ok, do: :sys_terminate_exit, else: :ok
      r = Check.run(Scenario.new(dying(other)))
      assert r.kind == :pass, Check.format(r)
    end
  end

  # A stop that gives up after a time, and the acknowledgement that comes
  # later and makes the connection again: the time limit is a timer.
  describe "no script, in plain words" do
    test "a stop with a time limit that runs out" do
      scenario =
        pair(@fix, :give_up_and_cut, :late_ack, {@fix, :not_this, [:bob, :shutdown]})
        |> Map.merge(%{clock: :quiet, bounds: %{max_int: 1000, max_spawns: 1}})
        |> Scenario.new()

      r = Check.run(scenario)
      assert r.kind == :counterexample, Check.format(r)

      assert_raise ArgumentError,
                   ~r/cannot replay this trace: step \d+: a timer fires here, or time passes: the time limit of a call, of a stop or of a start/,
                   fn ->
                     Replay.script(r, scenario)
                   end
    end

    test "a start with a time limit that runs out" do
      scenario =
        pair(@fix, :idle, :idle, {@fix, :not_this, [:alice, {{:error, :timeout}, :nothing}]})
        |> Map.merge(%{
          files: [@file_, "test/fixtures/link_signals.ex"],
          clients: [
            alice: {Fix.LinkSignals.Start, :start, [:hang]},
            bob: {@fix, :idle, [{:pid, :alice}]}
          ],
          clock: :quiet,
          bounds: %{max_spawns: 1, max_int: 200, max_call_timeouts: 1},
          expect_exit: [spawned1: :killed]
        })
        |> Scenario.new()

      r = Check.run(scenario)
      assert r.kind == :counterexample, Check.format(r)

      assert_raise ArgumentError,
                   ~r/cannot replay this trace: step \d+: a timer fires here, or time passes/,
                   fn ->
                     Replay.script(r, scenario)
                   end
    end

    test "a :sys request to a process of another node" do
      scenario =
        pair(Fix.RemoteStop.State, :ask, :serve, {@fix, :not_this, [:bob, :ok]})
        |> Map.merge(%{clock: :quiet, bounds: %{max_int: 1000, max_spawns: 1}})
        |> Scenario.new()

      r = Check.run(scenario)
      assert r.kind == :counterexample, Check.format(r)

      assert_raise ArgumentError,
                   ~r/a request to a process that goes through OTP's gen module here is not replayed \(:sys.get_state/,
                   fn ->
                     Replay.script(r, scenario)
                   end
    end
  end

  # The model runs OTP's supervisor from its source, and replaces a
  # stubbed function there too: so does the script's copy of it.
  @tag :full
  @tag timing: :full
  test "a stub of the timer that the supervisor starts for a child's shutdown" do
    scenario =
      tree_scenario(:serve,
        files: [@file_, "test/fixtures/replay_controls.ex"],
        stubs: %{{:erlang, :start_timer, 3} => {Fix.ReplayControls.Timer, :no_timer}}
      )

    scenario = Scenario.new(scenario)
    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)

    assert Enum.any?(
             r.assumptions,
             &(&1 =~ ":erlang.start_timer/3 is replaced by the scenario's stub")
           )

    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario))
    out = reproduced(Path.expand(path))
    assert out =~ "Replaying with clock and timer stubs"
    assert out =~ "bob: {:ok, [:job]}"
  end

  @tag :full
  test "the same connection carries the saved job before the supervisor DOWN" do
    assert_raise ArgumentError, ~r/sent before the DOWN .* over the same connection/, fn ->
      tree(:forward, :halt)
    end
  end

  @tag :full
  @tag timing: :full
  test "draining before the halt delivers the job" do
    assert reproduced(tree(:forward, :drain)) =~ "alice: {:ok, {[:job], [:job]}}"
  end

  @tag :full
  @tag timing: :full
  test "the worker hands the job to the sink during termination" do
    assert reproduced(tree(:serve)) =~ "bob: {:ok, [:job]}"
  end

  @tag :full
  @tag timing: :full
  test "a registered supervisor uses the same shutdown order" do
    assert reproduced(tree(:named)) =~ "bob: {:ok, [:job]}"
  end

  @tag :full
  test "brutal kill loses the job on the peers" do
    assert reproduced(tree(:brutal)) =~ "bob: {:ok, []}"
  end
end
