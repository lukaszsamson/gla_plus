defmodule GlaPlus.Step221AsyncReplayTest do
  @moduledoc """
  Counterexamples found with `async_signals: :all` on real processes: the
  script keeps a message until its step, or takes the step that sends a
  signal later (`GlaPlus.Replay.Local`), and refuses what neither does.
  """
  use ExUnit.Case, async: true
  import GlaPlus.ReplayRuns
  alias GlaPlus.{Check, Laws, Replay}

  @moduletag :tlc
  @moduletag timeout: 300_000

  setup_all context, do: start_searches(context)

  @file_ "test/fixtures/replay221.ex"
  Code.require_file("fixtures/replay221.ex", __DIR__)
  Code.require_file("fixtures/replay222.ex", __DIR__)
  Code.require_file("fixtures/local_messages.ex", __DIR__)
  Code.require_file("fixtures/membership221.ex", __DIR__)

  defp program(fun, args, law, more \\ []) do
    Map.merge(
      %{
        name: "step221_replay_#{Enum.join([fun | args], "_")}_#{law}",
        files: [@file_],
        async_signals: :all,
        clients: [alice: {Fix.Replay221, fun, args}],
        bounds: %{max_spawns: 3},
        finally: [{Fix.Replay221, law}]
      },
      Map.new(more)
    )
  end

  defp script(scenario), do: replay_script(__MODULE__, scenario)
  defp ran(scenario), do: scenario |> script() |> reproduced()
  # (with a message that the script has kept: step 222)
  defp ran_late(scenario), do: scenario |> script() |> delayed()

  defp refused(scenario, reason) do
    {r, s} = replay_case(__MODULE__, scenario)
    assert_raise ArgumentError, reason, fn -> Replay.script(r, s) end
  end

  test "a message that arrives after a later one of another process" do
    out = ran_late(program(:relay, [:send], :direct_first))
    assert out =~ "alice: {:ok, [:relayed, :direct]}"
    assert out =~ "1 message was kept by the script and delayed"
    refute out =~ "not in its place"
  end

  @tag :full
  test "the same for a message to a name, a cast and a GenServer.reply" do
    for how <- [:name, :cast, :reply] do
      assert ran_late(program(:relay, [how], :direct_first)) =~
               "alice: {:ok, [:relayed, :direct]}"
    end
  end

  test "a DOWN cannot be kept: the process ends later" do
    out = ran(program(:timer_down, [], :down_first))
    assert out =~ "alice: {:ok, [:tick, :down]}"
    assert out =~ ~r/\[spawned1\] returns :ok, EXITS with :normal   \(taken here/
    refute out =~ "kept by the script"
  end

  @tag :full
  test "a DOWN before the timer" do
    out = ran(program(:timer_down, [], :tick_first))
    assert out =~ "alice: {:ok, [:down, :tick]}"
    refute out =~ "Not in their place"
  end

  @tag :full
  test "the exit signal of a link before an earlier message" do
    assert ran_late(program(:answer_exit, [], :answer_first)) =~ "alice: {:ok, [:exit, :answer]}"
  end

  @tag :full
  test "the answer of a server and the DOWN of its worker, in both orders" do
    assert ran(program(:server, [], :not_yet)) =~ "alice: {:ok, {:told, 0}}"
    assert ran(program(:server, [], :no_late)) =~ "alice: {:ok, {:told, 1}}"
  end

  @tag :full
  test "a deadlock: one who was told to end had not said its word" do
    out = ran(program(:told_to_end, [], :end_last, allow_crash: true))
    assert out =~ "Deadlock: every process was let go"
  end

  # The traces of step 200. Their property is about two runs, so the script
  # says that the run is the trace's, and no more.
  @tag :full
  test "the counterexamples of step 200" do
    for {m, fun, verdict} <- [
          {Fix.LocalMessages, :relay, "OUTCOME MATCHED WITH DELAYED MESSAGES"},
          {Fix.LocalMessages, :relay_named, "OUTCOME MATCHED WITH DELAYED MESSAGES"},
          {Fix.LocalMessages, :exit_other, "OUTCOME MATCHED WITH DELAYED MESSAGES"},
          {Fix.LocalMessages, :reply_down, "OUTCOME MATCHED WITH DELAYED MESSAGES"},
          {Fix.LocalMessages, :two_senders, "OUTCOME MATCHED"},
          {Fix.LocalMessages.Server, :worker_call, "OUTCOME MATCHED"}
        ] do
      path =
        script(%{
          name: "step221_step200_#{fun}",
          files: ["test/fixtures/local_messages.ex"],
          async_signals: :all,
          clients: [c1: {m, fun, []}],
          bounds: %{max_spawns: 3},
          checks: [:one_outcome],
          clock: :quiet
        })

      {out, status} = elixir(path)
      assert {status, last(out)} == {0, verdict}, out
    end
  end

  @tag :full
  test "a member that the watcher never hears of (the law of step 221)" do
    {news, members} = {{Fix.Membership221, :news}, {Fix.Membership221, :members}}
    law = Laws.membership_consistent(news, members, nil: :alice)

    out =
      ran(%{
        name: "step221_replay_member",
        files: ["test/fixtures/membership221.ex"],
        async_signals: :all,
        clock: :quiet,
        servers: [
          registry: {Fix.Membership221.Registry, :ok},
          alice: {Fix.Membership221.Watcher, {:late, {:pid, :registry}}}
        ],
        clients: [bob: {Fix.Membership221, :join, [{:pid, :registry}]}],
        finally: [law]
      })

    assert out =~ "GlaPlus.Laws.Distributed.membership_consistent/7 is false for what the nodes"
  end

  # ---- what cannot be forced

  test "a DOWN that arrives after something that it is a cause of" do
    refused(
      program(:second_hand, [], :down_before_word),
      ~r/cannot replay this trace: step \d+: the DOWN message to alice for spawned1 was sent at step \d+, and alice has step \d+ \(a message from spawned2 arrives: :word\) before it/
    )
  end

  test "a DOWN of nobody, which a real monitor has in the mailbox at once" do
    refused(
      program(:nobody, [], :at_once),
      ~r/the effect of step \d+ \(.*monitor\(:process, #PID<spawned1>\)\) is there at once on a real node, and step \d+ \(receive times out\) is before it/
    )
  end

  test "several nodes" do
    scenario =
      program(:relay, [:send], :direct_first)
      |> Map.merge(%{
        name: "step221_replay_nodes",
        nodes: [left: [:alice], right: [:bob]],
        clients: [alice: {Fix.Replay221, :relay, [:send]}, bob: {Kernel, :self, []}]
      })

    refused(scenario, ~r/cannot replay this scenario: async_signals: :all on several nodes/)
  end

  # ---- traces that are none of the model's: the order of one sender

  @sent [
    hold: ~r/\[spawned2\] sends :first to alice/,
    first: ~r/a message from spawned2 arrives: :first/,
    second: ~r/a message from spawned2 arrives: :second/
  ]

  @tag :full
  test "two messages of one process in the wrong order are not given" do
    # (a third one overtakes them, so that the script has to keep both)
    path =
      script(%{
        name: "step221_replay_one_sender",
        files: ["test/fixtures/replay222.ex"],
        async_signals: :all,
        clients: [alice: {Fix.Replay222, :one_sender, []}],
        bounds: %{max_spawns: 3},
        finally: [{Fix.Replay222, :never, [[:relayed, :first, :second, :down]]}]
      })

    assert delayed(path) =~ "alice: {:ok, [:relayed, :first, :second, :down]}"

    controls([
      fn ->
        could_not(
          swap(path, "swapped.exs", @sent[:first], @sent[:second]),
          ~r/its sender has sent alice another one before, which has not arrived/
        )
      end,
      fn ->
        could_not(
          drop(path, "lost.exs", @sent[:second]),
          ~r/COULD NOT REPLAY/
        )
      end,
      # (the DOWN of the sender is one of its signals, too)
      fn ->
        ended = move_before(path, "early.exs", ~r/spawned2\] returns/, @sent[:second])
        early = move_before(ended, "early_down.exs", ~r/receives a down signal/, @sent[:second])

        could_not(
          early,
          ~r/a signal of step \d+ cannot arrive: the message of step \d+, which spawned2 sent alice before it, has not/
        )
      end,
      # (a message that nobody has sent)
      fn -> could_not(drop(path, "unsent.exs", @sent[:hold]), ~r/COULD NOT REPLAY/) end
    ])
  end

  test "the generator refuses such a trace, too" do
    signal = fn id, sent, gone ->
      %{
        id: id,
        from: :bob,
        to: :alice,
        kind: :mail,
        payload: {:m, id},
        address: nil,
        key: nil,
        born: sent,
        gone: gone,
        how: :arrived
      }
    end

    turn = fn n, p, op ->
      %{
        n: n,
        proc: p,
        do: :turn,
        op: op,
        text: "step #{n}",
        died: [],
        meta: %{
          act: op,
          p: p,
          turn: true,
          named: false,
          arrives: nil,
          traps: [],
          nobody: [],
          told: [],
          tells: [],
          whom: [],
          linked: []
        }
      }
    end

    comes = fn n, id ->
      %{
        n: n,
        proc: :alice,
        do: :nothing,
        text: "step #{n}",
        died: [],
        meta: %{
          act: "signal",
          p: :alice,
          turn: false,
          named: false,
          arrives: id,
          traps: [],
          nobody: [],
          told: [],
          tells: [],
          whom: [],
          linked: []
        }
      }
    end

    order = fn a, b ->
      GlaPlus.Replay.Local.schedule(
        [turn.(1, :bob, "send"), turn.(2, :bob, "send"), comes.(3, a), comes.(4, b)],
        [signal.(1, 1, if(a == 1, do: 3, else: 4)), signal.(2, 2, if(a == 2, do: 3, else: 4))],
        %{alive: fn _ -> true end, trap: fn _ -> false end, law: true}
      )
    end

    # (nothing is in between that needs a delay: neither is kept, step 222)
    assert {[%{n: 1} = one, %{do: :came, sent: 1}, %{n: 2} = two, %{do: :came, sent: 2}], []} =
             order.(1, 2)

    refute Map.has_key?(one, :hold) or Map.has_key?(two, :hold)

    assert_raise ArgumentError, ~r/step 3: .* arrives before .*, which was sent first/, fn ->
      order.(2, 1)
    end
  end

  test "the result is the trace's: the states of the model are kept for the script" do
    {r, _} = replay_case(__MODULE__, program(:relay, [:send], :direct_first))
    assert is_binary(r.states)
    assert Check.format(r) =~ ~r/a message from spawned\d arrives: :direct/
  end
end
