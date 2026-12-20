defmodule GlaPlus.Step131KernelReviewTest do
  @moduledoc """
  Two findings of a review of the kernel (GlaKernel.tla), each with the
  scenario that showed it, and with a copy of the kernel as it was, on
  which the scenario gives the wrong answer again.

  1. `node_steps: :together` takes a step that only its process or its
     node can tell before all others. A row of such steps that comes back
     to a state keeps every other step from being taken, so the steps
     that can go round are counted (`gla_turn`) and one state in
     `GlaMaxTurn` of them is taken with all its steps. Two kinds were not
     counted and can go round: a send to a pid of another node whose
     process is gone (no message is made), and under `clock: :quiet` a
     sleep of no time. A process that did one of them for ever went first
     for ever; a message on its way to another process never arrived, and
     the check passed where that message makes the process crash.

  2. A GenServer answers a call from another node with `{:stop, reason,
     reply, state}` and has a `terminate/2`. gen_server sends the reply
     when `terminate/2` is over, also when it raised. The model lost the
     reply where the exception came from a call of the kernel (a send to
     a name nobody has, a call to a server that is gone). The same
     functions run on two real nodes (`GlaPlus.TwoNodes`).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @compile {:no_warn_undefined, Fix.KernelReview131.Reply}
  @rows "test/fixtures/kernel_review_131.ex"
  @replies "test/fixtures/kernel_review_131_reply.ex"

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_131_reply_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@replies])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  # the check with a copy of the kernel in which `to` (once in it) is
  # `from` again: the kernel as it was
  defp before_fix({from, to}, fun) do
    dir = Path.join(System.tmp_dir!(), "gla_131_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    # (one by one: the directory itself is a link in a build)
    for entry <- File.ls!(GlaPlus.RunDir.priv()),
        do: File.cp_r!(Path.join(GlaPlus.RunDir.priv(), entry), Path.join(dir, entry))

    file = Path.join(dir, "tla/GlaKernel.tla")
    text = File.read!(file)
    assert length(String.split(text, to)) == 2, "not once in the kernel: #{to}"
    File.write!(file, String.replace(text, to, from))
    before = System.get_env("GLA_PRIV")
    System.put_env("GLA_PRIV", dir)

    try do
      fun.()
    after
      if before, do: System.put_env("GLA_PRIV", before), else: System.delete_env("GLA_PRIV")
      File.rm_rf!(dir)
    end
  end

  describe "a row of steps that go first and comes back to a state" do
    @dead_send {"THEN (IF GlaRound(gla_s.o) THEN 5 ELSE 4)",
                "THEN (IF GlaRound(gla_s.o) \\/ ~WaitMail(p, gla_s.o) THEN 5 ELSE 4)"}
    @no_time {"IF GlaWakes(p) THEN (IF GlaClock THEN 1 ELSE 2)",
              "IF GlaWakes(p) THEN (IF GlaClock /\\ frame[p].wait.after.i > 0 THEN 1 ELSE 2)"}

    defp row(name, how, opts) do
      Map.merge(
        %{
          name: "kernel_review_131_#{how}_#{name}",
          files: [@rows],
          nodes: [a: [:alice], b: [:bob], c: [:carol]],
          clients: [
            alice: {Fix.KernelReview131, :watches, [{:pid, :bob}, {:pid, :carol}, how]},
            bob: {Fix.KernelReview131, :ends, [{:pid, :alice}, {:pid, :carol}]},
            carol: {Fix.KernelReview131, :waits, [{:pid, :alice}, {:pid, :bob}]}
          ]
        },
        Map.new(opts)
      )
    end

    defp verdict(r), do: {r.kind, r.property}

    # Carol's crash, with the steps apart and together
    defp crash(how, clock) do
      apart = Check.run(row("apart_#{clock}", how, clock: clock))
      assert verdict(apart) == {:counterexample, "NoCrash"}, Check.format(apart)

      together =
        Check.run(row("together_#{clock}", how, clock: clock, node_steps: :together))

      assert verdict(together) == {:counterexample, "NoCrash"}, Check.format(together)
      assert together.stats[:node_steps_first] == nil
    end

    test "messages to a process of another node that is gone" do
      crash(:pesters, false)
      crash(:pesters, :quiet)
    end

    test "messages to a process that is gone, as the kernel was: a pass" do
      r =
        before_fix(@dead_send, fn ->
          Check.run(row("before", :pesters, node_steps: :together))
        end)

      assert verdict(r) == {:pass, nil}
      assert r.exhaustive
    end

    test "sleeps of no time under the quiet clock" do
      crash(:naps, :quiet)
      crash(:polls, :quiet)
    end

    test "sleeps of no time, as the kernel was: a pass" do
      r =
        before_fix(@no_time, fn ->
          Check.run(row("before", :naps, clock: :quiet, node_steps: :together))
        end)

      assert verdict(r) == {:pass, nil}
      assert r.exhaustive
    end

    # What is left. Each of these sends makes a message on its way, so
    # the row ends at the bound of what is on its way to one process, and
    # the check with it: no pass, and not Carol's crash either, which the
    # steps apart find first.
    test "messages to a name of another node for ever: inconclusive, the bound" do
      apart = Check.run(row("apart", :calls_out, []))
      assert verdict(apart) == {:counterexample, "NoCrash"}, Check.format(apart)

      together = Check.run(row("together", :calls_out, node_steps: :together))
      assert together.kind == :inconclusive, Check.format(together)
      assert together.reason =~ "mailbox bound exceeded"
    end
  end

  describe "the reply of {:stop, reason, reply, state} to another node" do
    @trials 2
    @any_end {"/\\ (o.tag = \"ret\" \\/ (o.tag = \"exit\" /\\ \"class\" \\in DOMAIN o))",
              "/\\ ~(o.tag = \"exit\" /\\ \"class\" \\notin DOMAIN o)\n" <>
                "              /\\ ~(o.tag = \"sys\" /\\ SysCall(p, o.op, o.args, mbox, o.loc).kind = \"exit\")"}

    # what the caller has at the end of every run of the model
    defp in_model(name, how) do
      r =
        Check.run(%{
          name: "kernel_review_131_reply_#{how}#{name}",
          files: [@replies],
          nodes: [left: [:alice], right: [:bob]],
          clients: [
            alice: {Fix.KernelReview131.Reply, :asks, [{:pid, :bob}]},
            bob: {Fix.KernelReview131.Reply, :"serves_#{how}", [{:pid, :alice}]}
          ],
          keep_alive: [:alice, :bob],
          checks: [:one_outcome],
          skip_generic: ["NoCrash"]
        })

      # (the server ends with an error in every run of most of these:
      # "no run reaches a successful terminal state")
      assert r.terminals != nil and r.kind in [:pass, :inconclusive], Check.format(r)
      Enum.uniq(for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob}))
    end

    for {how, caller} <- [
          returns: {:ok, :bye},
          raises: {:ok, :bye},
          exits: {:ok, :bye},
          sends: {:ok, :bye},
          calls: {:ok, :bye},
          kills: {:exit, :killed}
        ] do
      test "terminate/2 #{how}: one outcome, and the one two nodes show", %{dir: dir} do
        outcomes = in_model("", unquote(how))
        assert outcomes == [{{:ok, unquote(caller)}, {:ok, :served}}]

        seen =
          for _ <- 1..@trials,
              do: TwoNodes.run(dir, Fix.KernelReview131.Reply, :asks, :"serves_#{unquote(how)}")

        assert Enum.uniq(seen) == outcomes
      end
    end

    # erlang:exit_signal(self(), kill), which Elixir 1.21 compiles
    # Process.exit(self(), :kill) to, returns and leaves a signal of the
    # process to itself: gen_server goes on to reply and to exit with the
    # stop's reason until the signal is handled. One BEAM (OTP 27, 28 and
    # 29, 6001 servers each, the same counts on all three) showed three
    # ends: the reply and a monitor that reads :normal (5978), the reply and
    # :killed (17), no reply and :killed (6). The kernel's exit is one
    # step, so it has no run for the second: the check stops.
    test "terminate/2 sends itself an asynchronous kill: not modelled", %{dir: dir} do
      r =
        Check.run(%{
          name: "kernel_review_131_reply_signals",
          files: [@replies],
          nodes: [left: [:alice], right: [:bob]],
          clients: [
            alice: {Fix.KernelReview131.Reply, :asks, [{:pid, :bob}]},
            bob: {Fix.KernelReview131.Reply, :serves_signals, [{:pid, :alice}]}
          ],
          keep_alive: [:alice, :bob],
          checks: [:one_outcome],
          skip_generic: ["NoCrash"]
        })

      assert r.kind == :unsupported and r.reason =~ "asynchronous exit signal of a GenServer",
             Check.format(r)

      for _ <- 1..@trials do
        assert {{:ok, caller}, {:ok, :served}} =
                 TwoNodes.run(dir, Fix.KernelReview131.Reply, :asks, :serves_signals)

        assert caller in [{:ok, :bye}, {:exit, :killed}]
      end

      # (the three ends on this VM: a server that works for a while in
      # terminate/2 before it returns, so that the signal finds it at
      # different places)
      ends =
        for n <- 0..3000, uniq: true do
          {:ok, server} = GenServer.start(Fix.KernelReview131.Stopper, {:signals, n})
          ref = Process.monitor(server)

          reply =
            try do
              GenServer.call(server, :stop, :infinity)
            catch
              :exit, {reason, {GenServer, :call, _}} -> {:exit, reason}
            end

          {reply, receive(do: ({:DOWN, ^ref, _, _, reason} -> reason))}
        end

      assert ends -- [{:bye, :normal}, {:bye, :killed}, {{:exit, :killed}, :killed}] == []
    end

    # A process that is no GenServer: the kernel sends the signal as any
    # other and the process goes on until it is handled.
    test "a process that sends itself an asynchronous kill: what two nodes show is in the model",
         %{dir: dir} do
      r =
        Check.run(%{
          name: "kernel_review_131_signals_itself",
          files: [@replies],
          nodes: [left: [:alice], right: [:bob]],
          clients: [
            alice: {Fix.KernelReview131.Reply, :signals_itself, [{:pid, :bob}]},
            bob: {Fix.KernelReview131.Reply, :idle, [{:pid, :alice}]}
          ],
          keep_alive: [:alice, :bob],
          checks: [:one_outcome],
          async_signals: true,
          expect_exit: [spawned1: :killed],
          bounds: %{max_spawns: 1}
        })

      # (several ends: the check's answer to "one outcome" is a run of another)
      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

      model = Enum.sort(Enum.uniq(for t <- r.terminals, do: elem(t.alice, 1)))

      assert model == [
               {:killed, false, false},
               {:killed, true, false},
               {:killed, true, true},
               {:normal, true, true}
             ]

      for _ <- 1..@trials do
        assert {{:ok, seen}, {:ok, :ok}} =
                 TwoNodes.run(dir, Fix.KernelReview131.Reply, :signals_itself, :idle)

        assert seen in model
      end

      # (and many times on this VM: 100000 runs each on OTP 27, 28 and 29
      # and on Elixir 1.21.0-rc.0 showed {:normal, true, true} only, a
      # process this short ends before it handles the signal; the server
      # of the test above, which works longer, shows that it can come
      # earlier)
      here = for _ <- 1..3000, uniq: true, do: Fix.KernelReview131.Reply.signals_itself(nil)
      assert here -- model == []
    end

    test "as the kernel was: no reply behind a send or a call that raises" do
      before_fix(@any_end, fn ->
        assert [{{:ok, {:exit, {:badarg, _}}}, {:ok, :served}}] = in_model("_before", :sends)
        assert [{{:ok, {:exit, {:noproc, _}}}, {:ok, :served}}] = in_model("_before", :calls)
        assert in_model("_before", :raises) == [{{:ok, {:ok, :bye}}, {:ok, :served}}]
      end)
    end
  end
end
