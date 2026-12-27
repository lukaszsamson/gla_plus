defmodule GlaPlus.Step200LocalMessagesTest do
  @moduledoc """
  `async_signals: :all`: ordinary messages inside a node are on their way
  too. Fixture `test/fixtures/local_messages.ex`; docs/STEP41.md, step 200.

  What the BEAM shows (the receiver has its messages off heap) has to be among
  the outcomes of the model. That a message arrives after a later one of
  another process is too rare on the BEAM to be asked for here:
  campaigns/task_stream/beam/relay.exs sees it some times in millions of runs.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  alias Fix.LocalMessages.Server

  @moduletag :tlc
  @moduletag timeout: 300_000
  @fixture "test/fixtures/local_messages.ex"
  @runs 300

  setup_all do
    unless Code.ensure_loaded?(Fix.LocalMessages), do: Code.compile_file(@fixture)
    :ok
  end

  defp scenario(mod, fun, mode) do
    %{
      name: "local_messages_#{fun}_#{mode}",
      files: [@fixture],
      clients: [client: {mod, fun, []}],
      bounds: %{max_spawns: 3},
      allow_crash: true,
      async_signals: mode,
      observe: {GlaPlus.ModelCase, :results}
    }
  end

  defp check(mod, fun, mode), do: Check.run(scenario(mod, fun, mode))

  defp model(mod, fun, mode) do
    r = check(mod, fun, mode)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    Enum.sort(Enum.uniq(for t <- r.terminals, {:ok, x} = t.client, do: x))
  end

  defp beam(mod, fun) do
    Enum.uniq(
      for _ <- 1..@runs do
        {pid, ref} =
          :erlang.spawn_opt(fn -> exit({:result, apply(mod, fun, [])}) end, [
            :monitor,
            message_queue_data: :off_heap
          ])

        receive do
          {:DOWN, ^ref, _, ^pid, reason} ->
            assert {:result, x} = reason
            x
        after
          5_000 -> flunk("#{fun} does not end")
        end
      end
    )
  end

  # the ends with false, true and :all
  defp ends(mod \\ Fix.LocalMessages, fun, off, on, all) do
    assert beam(mod, fun) -- all == []
    assert model(mod, fun, false) == Enum.sort(off)
    assert model(mod, fun, true) == Enum.sort(on)
    assert model(mod, fun, :all) == Enum.sort(all)
  end

  test "a message arrives after one that was sent later by way of another process" do
    sent = {:direct, :relayed}
    ends(:relay, [sent], [sent], [sent, {:relayed, :direct}])
  end

  @tag :full
  test "... to a name, and a cast" do
    sent = {:direct, :relayed}
    ends(:relay_named, [sent], [sent], [sent, {:relayed, :direct}])
  end

  @tag :full
  test "two senders: any order" do
    any = [{:a, :b}, {:b, :a}]
    ends(:two_senders, any, any, any)
  end

  @tag :full
  test "one sender: its order" do
    ends(:one_sender, [{1, 2}], [{1, 2}], [{1, 2}])
  end

  @tag :full
  test "a message and an exit signal of one sender: its order" do
    sent = [{:m, {:exit, :bye}}]
    ends(:exit_same, sent, sent, sent)
  end

  @tag :full
  test "a message and the death of its sender (a link): its order" do
    linked = [{:m, {:exit, :normal}}]
    ends(:link_same, linked, linked, linked)
  end

  @tag :full
  test "... (a monitor): its order" do
    down = [{:m, {:down, :normal}}]
    ends(:down_same, down, down, down)
  end

  test "a message and an exit signal of two senders: both orders" do
    sent = {:m, {:exit, :bye}}
    ends(:exit_other, [sent], [sent], [sent, {{:exit, :bye}, :m}])
  end

  @tag :full
  test "a message to itself is there at once" do
    sent = [{:mine, :other}]
    ends(:to_self, sent, sent, sent)
  end

  test "an answer and the DOWN of a process that ends after it: both orders" do
    sent = {:reply, {:down, :normal}}
    ends(:reply_down, [sent], [sent], [sent, {{:down, :normal}, :reply}])
  end

  @tag :full
  test "GenServer.call: the answer is ahead of the DOWN of the server" do
    one = [{:stopped, :normal}]
    ends(Server, :stop_call, one, one, one)
  end

  @tag :full
  test "GenServer.call: a DOWN of another process may be there with the answer" do
    any = [{:told, :down}, {:told, :not_yet}]
    ends(Server, :worker_call, any, any, any)
  end

  @tag :full
  test "the result says which order is kept" do
    says = fn mode ->
      r = check(Fix.LocalMessages, :one_sender, mode)
      Enum.find(r.assumptions, &String.starts_with?(&1, "delivery:"))
    end

    for mode <- [false, true] do
      assert says.(mode) =~ "a message is in it when it is sent"
      assert says.(mode) =~ "messages of different senders arrive in the order in which they were"
    end

    assert says.(:all) =~ "of one sender to one receiver arrive in the order in which they were"
    assert says.(:all) =~ "those of different senders in any order"
    refute says.(:all) =~ "a message is in it when it is sent"
  end

  test "a counterexample names what arrives, and has no replay" do
    s = Map.put(scenario(Fix.LocalMessages, :relay, :all), :checks, [:one_outcome])
    r = Check.run(s)
    assert r.kind == :counterexample
    assert Check.format(r) =~ ~r/a message from spawned\d arrives: :relayed/

    assert_raise ArgumentError, ~r/async_signals: :all/, fn ->
      Replay.script(r, s)
    end
  end

  test "async_signals is false, true or :all" do
    assert_raise ArgumentError, ~r/async_signals: expects false, true or :all/, fn ->
      Scenario.new(%{
        name: "x",
        clients: [c1: {Fix.LocalMessages, :relay, []}],
        async_signals: :some
      })
    end
  end
end
