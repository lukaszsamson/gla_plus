defmodule GlaPlus.Step95SharedCallsTest do
  @moduledoc """
  What made two shards of the unmodified `Group.Replica` a module TLC
  reads (step 94), each against the BEAM and with its switch off.

  A recursive function with steps that is called from a place that is not
  the last call of a loop is process code written once and called through
  a return frame (`effect_loop/4`; `GLA_SHARED_CALLS=0`: an operator per
  call, with the caller's continuation built in, as before). The fifteen
  clauses of `Group.Replica.take_priority_control_turn/2` each call
  `handle_info/2` and then the turn again: fifteen copies of the
  callback and of every loop it calls, each with its own copies.

  Here the shape of that turn: a `receive` with several clauses whose
  bodies are the same up to the names, each calling a recursive function
  with effects and then itself; a message no clause takes ahead of two
  that are taken, a guard that fails, `after 0`, and what is left in the
  mailbox afterwards.

  A function without steps that is not small and cannot be an operator,
  because a closure with effects may get to it (`Enum.uniq/1` of a
  stream), is process code written once too (`shared_nosteps?/1`;
  `GLA_SHARED_NOSTEPS=0`: written out at every call). Here such
  functions given a stream whose stages send.

  `GLA_SHARED_DEFS=1` (off by default): a definition that is another one
  up to the names of its variables is a call of that one.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag timeout: 600_000

  @helpers ~S"""
    def drain(acc \\ []) do
      receive do
        m -> drain([m | acc])
      after
        0 -> Enum.reverse(acc)
      end
    end

    # (as handle_info/2 there: effects, and a call of itself that is not
    # its last call)
    def handle({:a, n}, state) when n > 0 do
      send(self(), {:note, n})
      {:noreply, next} = handle({:a, n - 1}, state)
      {:noreply, [n | next]}
    end

    def handle({:a, _}, state), do: {:noreply, state}

    def handle(msg, state) do
      send(self(), {:seen, msg})
      {:noreply, [msg | state]}
    end

    def echo(0), do: 0

    def echo(n) do
      send(self(), :echo)

      receive do
        :echo -> 1 + echo(n - 1)
      end
    end

    # (its last call is a call of itself, after a call of process code
    # that is written while this is)
    def count(0, acc), do: acc

    def count(n, acc) do
      one = echo(1)
      count(n - 1, acc + one)
    end

    def turn(state, 0), do: state

    def turn(state, remaining) do
      receive do
        {:a, n} = msg when n >= 0 ->
          {:noreply, next} = handle(msg, state)
          turn(next, remaining - 1)

        {:b, _} = msg ->
          {:noreply, next} = handle(msg, state)
          turn(next, remaining - 1)

        {:c, _, _} = msg ->
          {:noreply, next} = handle(msg, state)
          turn(next, remaining - 1)

        {:d} = msg ->
          {:noreply, next} = handle(msg, state)
          turn(next, remaining - 1)
      after
        0 -> state
      end
    end
  """

  @statements [
    # a message no clause takes ahead of two that are taken; one turn
    # takes the first of those and leaves the rest as it was
    ~S|send(self(), :other); send(self(), {:b, 1}); send(self(), {:a, 2}); r = turn([], 1); {r, drain()}|,
    # the same, as many turns as there are messages
    ~S|send(self(), :other); send(self(), {:b, 1}); send(self(), {:a, 2}); r = turn([], 5); {r, drain()}|,
    # a guard that fails: the message stays, the one behind it is taken
    ~S|send(self(), {:a, -1}); send(self(), {:d}); send(self(), {:c, 1, 2}); r = turn([:s], 2); {r, drain()}|,
    # nothing that is taken: after 0
    ~S|send(self(), :x); send(self(), {:a, -3}); send(self(), {:b}); r = turn([], 3); {r, drain()}|,
    # an empty mailbox
    ~S|{turn([], 2), drain()}|,
    # the turn not called last (a mailbox of four is the bound)
    ~S|for m <- [:y, {:c, 1, 2}, {:d}, {:a, 1}], do: send(self(), m); r = turn([], 3); {hd(r), r, drain()}|
  ]

  # More turns of a loop than a process may have return frames (16): the
  # loop's last call is no frame. (It was one when other process code
  # had been written inside the loop's: see tail_k/1.)
  @tag :full
  test "a loop called through a frame runs on without a frame for every turn" do
    statements = [~S|{count(40, 0), drain()}|]
    assert Fuzz.compare(statements, helpers: @helpers) == [:same]
  end

  # Functions of Enum without steps of their own, given something lazy
  # whose stages have effects, and given a closure with effects.
  @lazy [
    ~S|s = Stream.map([1, 2, 1], fn x -> send(self(), {:m, x}); x end); {Enum.uniq(s), drain()}|,
    ~S|s = Stream.map([3, 1, 2], fn x -> send(self(), x); x * 2 end); {Enum.reverse(s), Enum.to_list(Stream.take(s, 1)), drain()}|,
    ~S|{Enum.uniq_by([1, 2, 3, 4], fn x -> send(self(), {:u, x}); rem(x, 2) end), drain()}|,
    ~S|{Enum.uniq(MapSet.new([1, 2])), Enum.reverse(%{a: 1}), Enum.to_list(1..3), Enum.uniq([1, 1, 2])}|
  ]

  defp with_env(name, value, fun) do
    old = System.get_env(name)
    if value, do: System.put_env(name, value), else: System.delete_env(name)

    try do
      fun.()
    after
      if old, do: System.put_env(name, old), else: System.delete_env(name)
    end
  end

  defp same(statements), do: List.duplicate(:same, length(statements))

  test "a turn of several clauses that call a recursive function with effects: as on the BEAM" do
    assert Fuzz.compare(@statements, helpers: @helpers) == same(@statements)
  end

  @tag :full
  test "the same with an operator per call (GLA_SHARED_CALLS=0)" do
    r = with_env("GLA_SHARED_CALLS", "0", fn -> Fuzz.compare(@statements, helpers: @helpers) end)
    assert r == same(@statements)
  end

  @tag :full
  test "functions without steps given a stream with effects: as on the BEAM" do
    assert Fuzz.compare(@lazy, helpers: @helpers) == same(@lazy)
  end

  test "the same written out at every call (GLA_SHARED_NOSTEPS=0)" do
    r = with_env("GLA_SHARED_NOSTEPS", "0", fn -> Fuzz.compare(@lazy, helpers: @helpers) end)
    assert r == same(@lazy)
  end

  @tag :full
  test "all of it with equal definitions written once (GLA_SHARED_DEFS=1)" do
    all = @statements ++ @lazy
    r = with_env("GLA_SHARED_DEFS", "1", fn -> Fuzz.compare(all, helpers: @helpers) end)
    assert r == same(all)
  end
end
