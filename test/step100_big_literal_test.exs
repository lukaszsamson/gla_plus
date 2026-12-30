defmodule GlaPlus.Step100BigLiteralTest do
  @moduledoc """
  An integer literal beyond TLC's integers (32 bits) cannot be written in
  a module: TLC would not read the module at all, whether the literal is
  reached or not (`@max_frame_counter`, 2^64 - 1, of group's snapshot.ex
  was such a one: step 97 ran a patched copy for it).

  The literal is now a stop: code that does not evaluate it runs as
  before, and where it is evaluated the check ends as inconclusive, never
  with a value. A comparison with the literal itself is decided without its
  value (step 217, test/step217_big_literals_test.exs).
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag timeout: 600_000

  @helpers ~S"""
    def limit(:small), do: 7
    def limit(:big), do: 18_446_744_073_709_551_615
    def limit(:low), do: -9_223_372_036_854_775_808

    def under?(n, which), do: n < limit(which)

    def kind(18_446_744_073_709_551_615), do: :max
    def kind(n) when is_integer(n), do: :other
  """

  test "a literal that is not evaluated changes nothing" do
    assert Fuzz.compare([~S|{limit(:small), under?(3, :small)}|], helpers: @helpers) == [:same]
  end

  test "a pattern that is such a literal does not match an integer of the model" do
    assert Fuzz.compare([~S|kind(3)|], helpers: @helpers) == [:same]
  end

  test "a literal that is evaluated stops the check" do
    for statement <- [~S|limit(:big)|, ~S|under?(3, :big)|, ~S|limit(:low)|] do
      assert [result] = Fuzz.compare([statement], helpers: @helpers)
      refute result == :same, statement
      refute match?({:different, _, model} when is_integer(model) or is_atom(model), result)
      assert inspect(result) =~ "exceeds TLC's range", "#{statement}: #{inspect(result)}"
    end
  end
end
