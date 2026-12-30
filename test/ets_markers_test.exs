defmodule GlaPlus.EtsMarkersTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc

  test "an explicitly supplied atom must be checked as an update_counter default" do
    expr = ~S"""
    t = :ets.new(:t, [])
    :ets.insert(t, {:key, 1})
    r = try do
      :ets.update_counter(t, :key, 2, :"$gla_no_default")
    rescue
      ArgumentError -> :badarg
    end
    {r, :ets.lookup(t, :key), :ets.update_counter(t, :key, 2)}
    """

    assert Fuzz.compare([expr]) == [:same]
  end

  test "any atom can be the name of a table" do
    expr = ~S"""
    t = :ets.new(:"$gla_no_item", [])
    :ets.info(t, :name)
    """

    assert Fuzz.compare([expr]) == [:same]
  end

  test "a user atom and the table id do not make a select continuation" do
    expr = ~S"""
    t = :ets.new(:t, [:ordered_set])
    :ets.insert(t, [{1}, {2}])
    ms = [{:_, [], [1]}]
    :ets.select({:"$gla_select_end", t, t, ms, 1, 1})
    """

    assert Fuzz.compare([expr]) == [:same]
  end

  test "only ordered sets reject the end marker as a stored key for next and prev" do
    expr = ~S"""
    for type <- [:set, :ordered_set] do
      t = :ets.new(:t, [type])
      k = :"$end_of_table"
      :ets.insert(t, {k, 1})
      f = fn fun ->
        try do
          fun.(t, k)
        rescue
          ArgumentError -> :badarg
        end
      end
      {f.(&:ets.next/2), f.(&:ets.prev/2)}
    end
    """

    assert Fuzz.compare([expr]) == [:same]
  end
end
