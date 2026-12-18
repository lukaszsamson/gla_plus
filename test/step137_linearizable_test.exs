defmodule GlaPlus.Step137LinearizableTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws}
  alias GlaPlus.Laws.Distributed

  def history(ops), do: ops
  def step(_, {:put, value}), do: {:ok, value}
  def step(value, :read), do: {value, value}

  defp valid?(ops),
    do: Distributed.linearizable(ops, {__MODULE__, :history}, 0, {__MODULE__, :step})

  test "an overlapping write can go first even if it is listed second" do
    assert valid?([{1, 4, {:put, 1}, :ok}, {2, 3, {:put, 2}, :ok}, {5, 6, :read, 1}])
    refute valid?([{1, 2, {:put, 1}, :ok}, {3, 4, {:put, 2}, :ok}, {5, 6, :read, 1}])
  end

  test "bad histories cannot silently pass" do
    assert_raise ErlangError, fn -> valid?([{2, 1, :read, 0}]) end
    assert_raise ErlangError, fn -> valid?([{1, 2, :read, 0}, {2, 3, :read, 0}]) end
    assert_raise ErlangError, fn -> valid?(for i <- 1..5, do: {i, i + 5, :read, 0}) end
  end

  @tag :tlc
  @tag timeout: 240_000
  test "two clients compete for a counter, a registry key or one pool slot" do
    for mode <- [:registry, :pool, :leaky, :split, :atomic] do
      {runner, initial} =
        if mode == :registry,
          do: {{Fix.Linearizable, :registry, []}, nil},
          else: {{Fix.Linearizable, :run, [mode]}, 0}

      r =
        Check.run(%{
          name: "linearizable_#{mode}",
          files: ["test/fixtures/linearizable.ex"],
          clients: [runner: runner],
          finally: [
            Laws.linearizable({Fix.Linearizable, :history}, initial, {Fix.Linearizable, :step})
          ]
        })

      if mode in [:registry, :pool, :atomic] do
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      else
        assert r.kind == :counterexample and
                 r.property == "GlaPlus.Laws.Distributed.linearizable/4",
               Check.format(r)
      end
    end
  end
end
