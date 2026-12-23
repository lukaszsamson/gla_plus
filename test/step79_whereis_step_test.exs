defmodule GlaPlus.Step79WhereisStepTest do
  @moduledoc """
  A lookup of a name (`Process.whereis/1`, `:erlang.whereis/1`,
  `GenServer.whereis/1`) is a step of its own also inside a recursive
  function, a closure and the function of an `Enum` loop: the process
  behind the name can end between two lookups. Before, a function whose
  only effect was the lookup was read in one step with what surrounds
  it, and two lookups in it always agreed.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  @helpers ~S"""
    def find(_name, 0), do: :none
    def find(name, n) do
      case Process.whereis(name) do
        nil -> find(name, n - 1)
        pid -> {n, is_pid(pid)}
      end
    end

    def seen(_name, 0, acc), do: acc
    def seen(name, n, acc), do: seen(name, n - 1, [Process.whereis(name) == nil | acc])
  """

  defp same(source, opts \\ []),
    do: assert(Fuzz.Proc.compare([source], [helpers: @helpers] ++ opts) == [:same])

  test "in a recursive function" do
    same("""
    isolated(fn ->
      Process.register(self(), :wh_a)
      a = find(:wh_a, 3)
      Process.unregister(:wh_a)
      {a, find(:wh_a, 2), seen(:wh_a, 2, [])}
    end)
    """)
  end

  @tag :full
  test "in a closure and in the function of a loop" do
    same("""
    isolated(fn ->
      f = fn n -> {Process.whereis(n), GenServer.whereis(n), :erlang.whereis(n)} end
      Process.register(self(), :wh_a)
      {a, b, c} = f.(:wh_a)
      {a == self(), b == self(), c == self(), f.(:wh_none),
       Enum.map([:wh_a, :wh_b], fn n -> Process.whereis(n) == nil end)}
    end)
    """)
  end

  test "the name can be given up between two lookups of a recursive function" do
    source = """
    isolated(fn ->
      me = self()
      p = spawn(fn ->
        Process.register(self(), :wh_r)
        send(me, :up)
        receive do :go -> :ok end
      end)
      receive do :up -> :ok end
      send(p, :go)
      seen(:wh_r, 2, [])
    end)
    """

    # whatever the BEAM shows is one of the model's outcomes
    same(source, race: true)

    # and the model has all three (the list is built back to front)
    assert [{:different, _, {:model_failed, outcomes}}] =
             Fuzz.Proc.compare([source], helpers: @helpers)

    assert outcomes =~ "3 outcomes"
    assert outcomes =~ "[true, false]"
  end
end
