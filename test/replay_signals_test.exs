defmodule GlaPlus.ReplaySignalsTest do
  use ExUnit.Case, async: true
  alias GlaPlus.Replay.Nodes

  defp signal(kind, born, gone, how) do
    %{
      from: :alice,
      to: :bob,
      address: nil,
      kind: kind,
      wire: true,
      born: born,
      gone: gone,
      how: how
    }
  end

  test "in-flight packets are unique in send order and include the step that cuts the link" do
    all = %{
      0 => signal(:mail, 1, 3, :arrived),
      1 => signal(:down, 3, 5, :lost),
      2 => signal(:monitor, 2, 4, :void),
      3 => signal(:mail, 2, :infinity, nil),
      4 => signal(:farexit, 5, 6, :arrived),
      5 => %{signal(:linkreq, 1, :infinity, nil) | wire: false}
    }

    steps = for n <- 1..6, do: %{n: n, flying: []}
    mail = {:mail, :alice, :bob}
    down = {:down, :alice, :bob}
    monitor = {:monitor, :alice, :bob}
    exit = {:farexit, :alice, :bob}

    assert Enum.map(Nodes.flying(steps, all), & &1.flying) == [
             [mail, down, exit],
             [mail, down, monitor, exit],
             [down, monitor, mail, exit],
             [down, mail, exit],
             [down, mail, exit],
             [mail]
           ]
  end

  test "a long sequence of disjoint flights reads the history once" do
    steps = for n <- 1..2000, do: %{n: n, flying: []}

    history =
      Stream.map(1..1000, fn id ->
        if id == 1, do: send(self(), :read_history)
        {id, signal(:mail, 2 * id - 1, 2 * id, :arrived)}
      end)

    for step <- Nodes.flying(steps, history) do
      expected = if rem(step.n, 2) == 1, do: [{:mail, :alice, :bob}], else: []
      assert step.flying == expected
    end

    assert_received :read_history
    refute_received :read_history
  end
end
