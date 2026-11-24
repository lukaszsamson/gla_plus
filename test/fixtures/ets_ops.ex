# ETS on tables private to the calling process, for comparing the model
# with the BEAM. Every function creates its own tables and returns data.
defmodule Fix.EtsOps do
  def set_basics do
    t = :ets.new(:t, [:set])
    true = :ets.insert(t, {:b, 2})
    true = :ets.insert(t, {:a, 1})
    true = :ets.insert(t, {:a, 10})
    false = :ets.insert_new(t, {:a, 99})
    true = :ets.insert_new(t, {:c, 3})
    before = {:ets.lookup(t, :a), :ets.lookup(t, :zz), :ets.member(t, :b)}
    true = :ets.delete(t, :b)
    {before, :ets.member(t, :b), Enum.sort(:ets.tab2list(t))}
  end

  def ordered_set_order do
    t = :ets.new(:t, [:ordered_set])
    :ets.insert(t, [{{:k, 3}, :c}, {{:k, 1}, :a}, {{:k, 2}, :b}])
    :ets.insert(t, {{:k, 1}, :a2})
    :ets.tab2list(t)
  end

  def bags do
    b = :ets.new(:b, [:bag])
    d = :ets.new(:d, [:duplicate_bag])
    for t <- [b, d], obj <- [{:k, 1}, {:k, 2}, {:k, 1}, {:j, 1}], do: :ets.insert(t, obj)
    :ets.delete_object(d, {:j, 1})
    {:ets.lookup(b, :k), :ets.lookup(d, :k), :ets.lookup(d, :j), :ets.lookup(b, :j)}
  end

  def named_and_keypos do
    :gla_named = :ets.new(:gla_named, [:named_table, :set, {:keypos, 2}])
    :ets.insert(:gla_named, {:value, :key})
    found = :ets.lookup(:gla_named, :key)
    true = :ets.delete(:gla_named)
    {found, :ets.new(:gla_named, [:named_table]) == :gla_named}
  end

  def match_object(who) do
    t = :ets.new(:t, [:ordered_set])

    :ets.insert(t, [{{"t", :p1, "a"}, %{n: 1}, {who, 1}}, {{"t", :p2, "b"}, %{n: 2}, {:other, 5}}])

    {:ets.match_object(t, {:_, :_, {who, :_}}),
     :ets.match_object(t, {{"t", :"$1", :"$1"}, :_, :_})}
  end

  def select(down) do
    t = :ets.new(:t, [:ordered_set])

    :ets.insert(t, [
      {{"t", :p1, "a"}, :m1, {{:r1, 1}, 1}},
      {{"t", :p2, "b"}, :m2, {{:r2, 1}, 4}},
      {{"u", :p3, "c"}, :m3, {{:r3, 1}, 2}}
    ])

    not_down = if down == [], do: [], else: [not: ors(:"$3", down)]

    {
      :ets.select(t, [{{:_, :_, {:"$3", :_}}, not_down, [:"$_"]}]),
      :ets.select(t, [{{{"t", :_, :"$1"}, :"$2", {:"$3", :_}}, not_down, [{{:"$1", :"$2"}}]}]),
      :ets.select(t, [{{:"$1", :_, {:_, :"$2"}}, [{:>, :"$2", 1}], [:"$1"]}]),
      :ets.select(t, [
        {{{:"$1", :"$2", :"$3"}, :"$4", {:"$5", :"$6"}}, [{:"=/=", :"$5", {:const, {:r2, 1}}}],
         [{{{{:"$5", :"$6"}}, {{:"$2", :"$1", :"$3", :"$4"}}}}]}
      ])
    }
  end

  defp ors(pos, [rep]), do: {:"=:=", pos, {rep}}
  defp ors(pos, [rep | rest]), do: {:or, {:"=:=", pos, {rep}}, ors(pos, rest)}

  def select_delete_and_batches do
    t = :ets.new(:t, [:ordered_set])
    :ets.insert(t, for(i <- [1, 2, 3, 4], do: {i, i * 2}))
    deleted = :ets.select_delete(t, [{{:"$1", :_}, [{:<, :"$1", 3}], [true]}])
    not_deleted = :ets.select_delete(t, [{{:"$1", :_}, [], [false]}])
    all = fold(:ets.select(t, [{{:"$1", :"$2"}, [], [:"$2"]}], 1), [])
    none = :ets.select(t, [{{:nope, :_}, [], [:"$_"]}], 5)
    {deleted, not_deleted, all, none}
  end

  defp fold(:"$end_of_table", acc), do: Enum.reverse(acc)
  defp fold({objects, cont}, acc), do: fold(:ets.select(cont), Enum.reverse(objects) ++ acc)

  def loops_touch_the_table do
    t = :ets.new(:t, [:set])
    Enum.each([1, 2, 3], fn i -> :ets.insert(t, {i, i}) end)
    for i <- [1, 3], do: :ets.delete(t, i)
    total = Enum.reduce([2, 9], 0, fn i, acc -> acc + length(:ets.lookup(t, i)) end)
    {total, :ets.tab2list(t)}
  end

  def errors(which) do
    t = :ets.new(:t, [:set])

    case which do
      :not_a_tuple ->
        :ets.insert(t, :oops)

      :no_table ->
        :ets.lookup(:gla_no_such_table, 1)

      :deleted ->
        :ets.delete(t)
        :ets.lookup(t, 1)
    end
  end

  # orelse / andalso stop at the operand that decides; `element` on a
  # non-tuple would otherwise fail the guard and lose the row.
  def short_circuit do
    t = :ets.new(:t, [:set])
    :ets.insert(t, [{:row, 2}, {:other, 5}])
    bad = {:element, 1, :"$2"}
    kept = :ets.select(t, [{{:"$1", :"$2"}, [{:orelse, {:==, :"$2", 2}, bad}], [:"$1"]}])
    none = :ets.select(t, [{{:"$1", :"$2"}, [{:andalso, {:==, :"$2", 2}, bad}], [:"$1"]}])
    also = :ets.select(t, [{{:"$1", :"$2"}, [{:andalso, {:==, :"$2", 7}, bad}], [:"$1"]}])
    three = :ets.select(t, [{{:"$1", :"$2"}, [{:orelse, false, {:==, :"$2", 5}, bad}], [:"$1"]}])
    both = :ets.select(t, [{{:"$1", :"$2"}, [{:or, {:==, :"$2", 2}, bad}], [:"$1"]}])
    {kept, none, also, three, both}
  end

  # the guard's arithmetic leaves the model's integer range
  def guard_arithmetic do
    t = :ets.new(:t, [:set])
    :ets.insert(t, {:row, 2})
    :ets.select(t, [{{:"$1", :"$2"}, [{:>, {:+, :"$2", 1}, :"$2"}], [:"$1"]}])
  end

  # states that hold table ids are compared as terms
  def compare_tables do
    a = :ets.new(:t, [:set])
    b = :ets.new(:t, [:set])

    {a == b, a < b or b < a,
     Enum.sort([%{t: b}, %{t: a}]) in [[%{t: a}, %{t: b}], [%{t: b}, %{t: a}]], max(a, a) == a}
  end
end
