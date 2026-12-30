defmodule GlaPlus.LibraryEdgesTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz
  @moduletag :tlc
  @moduletag timeout: 180_000

  test "match variables in heads and tuple constructors, and literal constants" do
    prefix = "t = :ets.new(:t, []); :ets.insert(t, {:const, 5}); "

    calls = [
      ~S|:ets.match_object(t, {:const, :"$01"})|,
      ~S|:ets.select_delete(t, [{{:const, :"$01"}, [], [true]}])|,
      ~S|:ets.select(t, [{{:const, :"$0"}, [], [:"$0"]}])|,
      ~S|:ets.select(t, [{{:const, :"$1"}, [], [:"$1"]}])|,
      ~S|:ets.select(t, [{{:_, :"$1"}, [], [{{:const, :"$2"}}]}])|,
      ~S|:ets.select(t, [{{:_, :"$1"}, [], [{{:const, {:const, :"$2"}}}]}])|
    ]

    assert Fuzz.compare(Enum.map(calls, &(prefix <> &1))) == List.duplicate(:same, length(calls))
  end

  test "a full select batch can end at a bound key" do
    expr = ~S|
      for type <- [:set, :ordered_set, :bag, :duplicate_bag] do
        t = :ets.new(:t, [type, {:keypos, 2}])
        :ets.insert(t, [{1, {:k, [1]}}, {2, {:k, [2]}}])
        for keys <- [[{:k, [1]}], [{:k, [1]}, {:k, [2]}], [{:k, [:_]}], [{:k, [:"$1"]}], [:_]] do
          ms = for k <- keys, do: {{:_, k}, [], [1]}
          {_, c} = :ets.select(t, ms, length(:ets.select(t, ms)))
          c == :"$end_of_table"
        end
      end|

    bag =
      ~S|t = :ets.new(:t, [:bag]); :ets.insert(t, [a: 1, a: 2]); {_, c} = :ets.select(t, [{{:a, :_}, [], [1]}], 1); :ets.select(c)|

    numeric =
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, {1, 2}); :ets.select(t, [{{1.0, :_}, [], [true]}, {{1, :_}, [], [true]}], 1)|

    assert Fuzz.compare([expr, bag, numeric], scenario: %{floats: :fractions}) ==
             [:same, :same, :same]
  end

  test "negative capture indices are invalid even without a match" do
    calls = [
      ~S|Regex.run(~r/a/, "a", capture: [-1])|,
      ~S|Regex.run(~r/a/, "b", capture: [0, -1])|,
      ~S|Regex.run(~r/a/, "a", capture: [0, 5])|
    ]

    assert Fuzz.compare(calls) == [:same, :same, :same]
  end

  test "tab before a repetition count is version dependent" do
    calls = [
      ~S|Regex.match?(Regex.compile!("a{\t2}"), "aa")|,
      ~S|Regex.run(Regex.compile!("a{\t2 \t, \t3\t}"), "aaaa")|,
      ~S|Regex.run(Regex.compile!("a{\t2}"), "a{\t2}")|
    ]

    assert Fuzz.compare(calls) == [:same, :same, :same]
  end

  test "list sorting preserves the order of numerically equal elements across halves" do
    expr =
      ~S|xs = [4, 2.0, 5, 1.0, 3, 2, 1, 2.0, 1, 1.0, 1, 4.0]; {Enum.map(Enum.sort(xs), &is_float/1), Enum.map(:lists.sort(xs), &is_float/1)}|

    assert Fuzz.compare([expr], scenario: %{floats: :fractions}) == [:same]
  end

  test "bulk ordered insertion respects key position, numeric equality and replacement order" do
    expr =
      ~S|t = :ets.new(:t, [:ordered_set, {:keypos, 2}]); :ets.insert(t, [a: 4, b: 2.0, c: 1, d: 2, e: 5, f: 1.0, g: 3]); :ets.insert(t, [h: 2.0, i: 1]); :ets.tab2list(t)|

    assert Fuzz.compare([expr], scenario: %{floats: :fractions}) == [:same]
  end
end
