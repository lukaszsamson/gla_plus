defmodule GlaPlus.Step93EtsMoreTest do
  @moduledoc """
  ETS functions that phoenixframework/group stopped the check at (step
  90): `update_counter/3,4`, `delete_all_objects/1`, `safe_fixtable/2`,
  `next/2` and `prev/2`. Each expression gives on the BEAM what it gives
  in the model.

  `next/2` and `prev/2` of a set follow the model's order of the keys
  (as `first/1` does), which is not the BEAM's: the expressions here
  walk an ordered_set, or a set of one key.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag timeout: 900_000

  @tag :full
  test "update_counter/3 and /4" do
    exprs = [
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:k, 1, 10}); {:ets.update_counter(t, :k, 2), :ets.update_counter(t, :k, -5), :ets.lookup(t, :k)}|,
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:k, 1, 10}); {:ets.update_counter(t, :k, {3, 4}), :ets.update_counter(t, :k, [{2, 1}, {3, -1}, {2, 1}]), :ets.update_counter(t, :k, []), :ets.lookup(t, :k)}|,
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:k, 8}); {:ets.update_counter(t, :k, {2, 1, 9, 0}), :ets.update_counter(t, :k, {2, 1, 9, 0}), :ets.update_counter(t, :k, {2, -3, -1, 7}), :ets.lookup(t, :k)}|,
      ~S|t = :ets.new(:t, []); {:ets.update_counter(t, :new, 1, {:x, 5}), :ets.update_counter(t, :new, [{3, 2}], {:x, 5, 5}), :ets.tab2list(t)}|,
      ~S|t = :ets.new(:t, []); {:ets.update_counter(t, :k, {3, 1}, {:x, 0, 0}), :ets.update_counter(t, :other, {2, 1, 0, 100}, {:x, 0}), Enum.sort(:ets.tab2list(t))}|,
      ~S|t = :ets.new(:t, [{:keypos, 2}]); :ets.insert(t, {1, :k, 5}); {:ets.update_counter(t, :k, 2), :ets.update_counter(t, :k, {1, 1}), :ets.lookup(t, :k)}|,
      # what fails, and that nothing has changed then
      ~S|t = :ets.new(:t, []); :ets.update_counter(t, :missing, 1)|,
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:k, :a}); :ets.update_counter(t, :k, 1)|,
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:k, 1}); :ets.update_counter(t, :k, {1, 1})|,
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:k, 1}); :ets.update_counter(t, :k, {3, 1})|,
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:k, 1}); :ets.update_counter(t, :k, :one)|,
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:k, 7}); r = try do :ets.update_counter(t, :k, [1]) catch :error, e -> e end; {r, :ets.lookup(t, :k)}|,
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:k, 7}); r = try do :ets.update_counter(t, :k, [{2, 1}, 1]) catch :error, e -> e end; {r, :ets.lookup(t, :k)}|,
      ~S|t = :ets.new(:t, []); r = try do :ets.update_counter(t, :k, [{2, 1}, 1], {:x, 4}) catch :error, e -> e end; {r, :ets.lookup(t, :k)}|,
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:k, 1, :a}); r = try do :ets.update_counter(t, :k, [{2, 1}, {3, 1}]) catch :error, e -> e end; {r, :ets.lookup(t, :k)}|,
      ~S|t = :ets.new(:t, []); r = try do :ets.update_counter(t, :k, {3, 1}, {:x, 0}) catch :error, e -> e end; {r, :ets.tab2list(t)}|,
      ~S|t = :ets.new(:t, []); :ets.update_counter(t, :k, 1, :no_tuple)|,
      ~S|t = :ets.new(:t, [:bag]); :ets.insert(t, {:k, 1}); :ets.update_counter(t, :k, 1)|
    ]

    assert Fuzz.compare(exprs) == List.duplicate(:same, length(exprs))
  end

  test "delete_all_objects/1 and safe_fixtable/2" do
    exprs = [
      ~S|t = :ets.new(:t, [:bag]); :ets.insert(t, [{1, :a}, {1, :b}, {2, :c}]); {:ets.delete_all_objects(t), :ets.tab2list(t), :ets.info(t, :size), :ets.insert(t, {3, :d}), :ets.tab2list(t)}|,
      ~S|t = :ets.new(:t, []); {:ets.safe_fixtable(t, true), :ets.insert(t, {1}), :ets.safe_fixtable(t, false), :ets.tab2list(t)}|,
      ~S|t = :ets.new(:t, []); :ets.safe_fixtable(t, :yes)|,
      ~S|t = :ets.new(:t, []); :ets.delete(t); :ets.delete_all_objects(t)|
    ]

    assert Fuzz.compare(exprs) == List.duplicate(:same, length(exprs))
  end

  @tag :full
  test "next/2 and prev/2" do
    exprs = [
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{3, :c}, {1, :a}, {2, :b}]); {:ets.first(t), :ets.next(t, 1), :ets.next(t, 2), :ets.next(t, 3), :ets.prev(t, 3), :ets.prev(t, 1), :ets.last(t)}|,
      # a key that is not there
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{10, :a}, {20, :b}]); {:ets.next(t, 15), :ets.prev(t, 15), :ets.next(t, 0), :ets.prev(t, 99), :ets.next(t, :atom), :ets.prev(t, :atom)}|,
      ~S|t = :ets.new(:t, [:ordered_set]); {:ets.next(t, 1), :ets.prev(t, 1)}|,
      # a walk
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{:b, 2}, {:a, 1}, {:c, 3}]); Enum.to_list(Stream.unfold(:ets.first(t), fn :"$end_of_table" -> nil; k -> {k, :ets.next(t, k)} end))|,
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:only, 1}); {:ets.next(t, :only), :ets.prev(t, :only)}|,
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:only, 1}); :ets.next(t, :missing)|,
      ~S|t = :ets.new(:t, []); :ets.insert(t, {:only, 1}); :ets.prev(t, :missing)|,
      # the end of the table is no key to go on from, also when it is one
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{1, :a}, {:"$end_of_table", 1}, {:zz, 1}]); :ets.next(t, :"$end_of_table")|,
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{1, :a}]); :ets.prev(t, :"$end_of_table")|,
      # a fixed ordered_set, a key deleted while going through it
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{1, 1}, {2, 2}]); :ets.safe_fixtable(t, true); :ets.delete(t, 1); {:ets.next(t, 1), :ets.first(t)}|,
      # fixed twice and released once: still fixed (an ordered_set, where
      # the next key does not depend on the BEAM's own order)
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{1, 1}, {2, 2}]); :ets.safe_fixtable(t, true); :ets.safe_fixtable(t, true); :ets.safe_fixtable(t, false); :ets.delete(t, 1); :ets.next(t, 1)|,
      # a set fixed twice and released twice is not fixed
      ~S|t = :ets.new(:t, []); :ets.insert(t, [{:a, 1}]); :ets.safe_fixtable(t, true); :ets.safe_fixtable(t, true); :ets.delete(t, :a); :ets.safe_fixtable(t, false); :ets.safe_fixtable(t, false); :ets.next(t, :a)|,
      # a set that was fixed and is not any more
      ~S|t = :ets.new(:t, []); :ets.insert(t, [{:a, 1}]); :ets.safe_fixtable(t, true); :ets.delete(t, :a); :ets.safe_fixtable(t, false); :ets.next(t, :a)|
    ]

    assert Fuzz.compare(exprs) == List.duplicate(:same, length(exprs))
  end

  @tag :full
  test "a key deleted from a fixed set: next/2 stops the check" do
    # (the BEAM gives the key that came after it in its own order)
    assert [unsupported: reason] =
             Fuzz.compare([
               ~S|t = :ets.new(:t, []); :ets.insert(t, [{:a, 1}, {:b, 2}]); :ets.safe_fixtable(t, true); k = :ets.first(t); :ets.delete(t, k); :ets.next(t, k)|
             ])

    assert reason =~ "fixed"
  end
end
