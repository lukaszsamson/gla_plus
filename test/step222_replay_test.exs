Code.require_file("fixtures/replay222.ex", __DIR__)

defmodule GlaPlus.Step222ReplayTest do
  @moduledoc """
  Replay with `async_signals: :all`, after the review of step 221: a verdict of its
  own for a run with delayed messages, messages to an alias, a gen_statem,
  signals that are on their way when the trace ends, and a monitor that
  arrives when both processes have ended.
  """
  use ExUnit.Case, async: true
  import GlaPlus.ReplayRuns
  alias GlaPlus.Replay
  alias Fix.Replay222, as: R

  @moduletag :tlc
  @moduletag timeout: 300_000

  setup_all context, do: start_searches(context)

  defp scenario(name, more) do
    Map.merge(
      %{
        name: "step222_replay_#{name}",
        files: ["test/fixtures/replay222.ex"],
        async_signals: :all,
        bounds: %{max_spawns: 3},
        allow_crash: true
      },
      Map.new(more)
    )
  end

  # alice's program and an answer that she can give
  defp gives(fun, args, answer, more \\ []) do
    scenario(
      Enum.join([fun | args], "_") <> "_#{:erlang.phash2(answer)}",
      [clients: [alice: {R, fun, args}], finally: [{R, :never, [answer]}]] ++ more
    )
  end

  defp script(scenario), do: replay_script(__MODULE__, scenario)

  # ---- the verdict

  test "a message that has to be delayed: the verdict says so" do
    out = delayed(script(gives(:row, [], {:sent, :none}, shared_ets: true)))
    assert out =~ "alice: {:ok, {:sent, :none}}"
    assert out =~ "1 message was kept by the script and delayed"

    assert out =~
             "Erlang guarantees the order of the signals of one process to another and no more"

    assert out =~ "A current OTP may show it rarely or never on one node"
    refute out =~ ~r/^REPRODUCED$/m
  end

  test "two senders in either order: the steps are moved, no message is delayed" do
    for order <- [[:one, :two], [:two, :one]] do
      out = reproduced(script(gives(:race, [], order)))
      assert out =~ "alice: {:ok, #{inspect(order)}}"
      refute out =~ "kept by the script"
    end
  end

  test "a property that is not asked of the nodes has the same distinction" do
    path = script(gives(:row, [], {:sent, :none}, shared_ets: true))
    not_asked = ~s|claim: {:not_asked, "it was not asked"}|
    law = ~r/claim: \{:law, .*?\}\},\n/s
    text = File.read!(path)
    assert [_] = Regex.scan(law, text)
    other = Path.join(Path.dirname(path), "not_asked.exs")
    File.write!(other, Regex.replace(law, text, not_asked <> ",\n"))
    {out, status} = elixir(other)
    assert {status, last(out)} == {0, "OUTCOME MATCHED WITH DELAYED MESSAGES"}, out
  end

  # ---- aliases

  test "a message to an alias is kept, and arrives" do
    assert delayed(script(gives(:by_alias, [:alias, false], [:relayed, :direct]))) =~
             "alice: {:ok, [:relayed, :direct]}"
  end

  @tag :full
  test "the same with the alias of a monitor, and with Process.send/3" do
    for how <- [:monitor, :options],
        do: delayed(script(gives(:by_alias, [how, false], [:relayed, :direct])))
  end

  # The trace says "is dropped", and it is the BEAM that drops it: the script
  # sends to the alias.
  test "the alias is taken away before the message arrives: the BEAM drops it" do
    out = delayed(script(gives(:by_alias, [:alias, true], [:relayed, :none])))
    assert out =~ "alice: {:ok, [:relayed, :none]}"
  end

  # ---- a gen_statem

  test "a cast to a gen_statem that arrives late, and one that does not" do
    lamp = [
      statems: [lamp: {R.Lamp, :ok}],
      clients: [alice: {R, :lamp, [{:pid, :lamp}]}]
    ]

    late = scenario("lamp_off", [finally: [{R, :never, [:off]}]] ++ lamp)
    assert delayed(script(late)) =~ "alice: {:ok, :off}"
    soon = scenario("lamp_on", [finally: [{R, :never, [:on]}]] ++ lamp)
    assert reproduced(script(soon)) =~ "alice: {:ok, :on}"
  end

  test "a state timeout is refused, for what it is" do
    scenario =
      scenario("lamp_timed",
        statems: [lamp: {R.Lamp, :timed}],
        clients: [
          alice: {R, :lamp_call, [{:pid, :lamp}]},
          bob: {R, :lamp_on, [{:pid, :lamp}]}
        ],
        finally: [{R, :never, [:dark]}]
      )

    {r, s} = replay_case(__MODULE__, scenario)

    assert_raise ArgumentError,
                 ~r/step \d+: a timer fires here.* a timeout of a gen_statem/,
                 fn ->
                   Replay.script(r, s)
                 end
  end

  # ---- on its way when the trace ends

  defp two(alice, bob, property) do
    args = if alice == :sleeper, do: [], else: [{:pid, :bob}]

    scenario("#{alice}_#{bob}_#{property}",
      clients: [alice: {R, alice, args}, bob: {R, bob, [{:pid, :alice}]}],
      invariants: [{R, property}]
    )
  end

  test "an exit signal or a DOWN that the property cannot see" do
    for {alice, bob} <- [trapper: :exit_to, watcher: :ends] do
      out = reproduced(script(two(alice, bob, :not_before)))
      assert out =~ "Fix.Replay222.not_before/1 is false for what the nodes have"
    end
  end

  test "an exit signal or a DOWN that the property sees in the mailbox" do
    for {alice, bob, what} <- [
          {:trapper, :exit_to, "the signal (exit) of bob to alice"},
          {:watcher, :ends, "the DOWN message to alice for bob"}
        ] do
      could_not(
        script(two(alice, bob, :not_unheard)),
        ~r/#{Regex.escape(what)} \(step \d+\) is still on its way when the trace ends.* the script cannot keep it/
      )
    end
  end

  test "a message on its way is a delay only if the property sees it" do
    out = reproduced(script(two(:sleeper, :tell, :not_before)))
    refute out =~ "kept by the script"
    assert delayed(script(two(:sleeper, :tell, :not_unheard))) =~ "1 message was kept"
  end

  # ---- a monitor that nobody is told of

  test "a monitor that arrives when both have ended" do
    out = reproduced(script(gives(:helper, [], {true, nil})))
    assert out =~ "alice: {:ok, {true, nil}}"
  end

  test "... and who made it has looked after the end of the other: the DOWN was there" do
    {r, s} = replay_case(__MODULE__, gives(:helper_look, [], {{true, nil}, :none}))

    assert_raise ArgumentError, ~r/cannot replay this trace: step \d+: /, fn ->
      Replay.script(r, s)
    end
  end
end
