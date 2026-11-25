# Library functions the compiler translates from the library's own code
# (:queue, :lists, Enum, ...), next to the ones it has operators for.
defmodule Fix.Libs do
  def q_fifo do
    q = :queue.new()
    q = :queue.in(1, q)
    q = :queue.in(2, q)
    q = :queue.in(3, q)
    {{:value, a}, q} = :queue.out(q)
    {{:value, b}, q} = :queue.out(q)
    q = :queue.in(4, q)
    {a, b, :queue.len(q), :queue.to_list(q), :queue.is_empty(q)}
  end

  def q_empty do
    q = :queue.new()
    {:queue.out(q), :queue.is_empty(q), :queue.len(q)}
  end

  def q_more do
    q = :queue.from_list([1, 2, 3])
    {{:value, x}, q} = :queue.out(q)

    {x, :queue.to_list(q), :queue.member(2, q), :queue.peek(q), :queue.to_list(:queue.in_r(0, q)),
     :queue.to_list(:queue.filter(fn x -> x != 2 end, q))}
  end

  def lists1 do
    {:lists.split(2, [1, 2, 3, 4]), :lists.delete(2, [1, 2, 3, 2]),
     :lists.keytake(:b, 1, a: 1, b: 2), :lists.last([1, 2, 3])}
  end

  def lists2 do
    {:lists.sort([3, 1, 2]), :lists.usort([3, 1, 3]), :lists.seq(1, 4), :lists.sum([1, 2, 3]),
     :lists.nth(2, [:a, :b]), :lists.zip([1, 2], [:a, :b])}
  end

  def lists3 do
    {:lists.partition(fn x -> x > 1 end, [1, 2, 3]), :lists.filter(fn x -> x > 1 end, [1, 2, 3]),
     :lists.any(fn x -> x > 2 end, [1, 2, 3]), :lists.flatten([[1], [2, [3]]]),
     :lists.keystore(:a, 1, [a: 1], {:a, 2})}
  end

  def enum1 do
    {Enum.find([1, 2, 3], fn x -> x > 1 end), Enum.find([1], :none, fn x -> x > 1 end),
     Enum.drop([1, 2, 3], 1), Enum.max([1, 3, 2]), Enum.min([3, 1])}
  end

  def enum2 do
    {Enum.map_reduce([1, 2], 0, fn x, a -> {x * 2, a + x} end), Enum.zip([1, 2], [:a, :b]),
     Enum.sort_by([3, 1, 2], fn x -> x end)}
  end

  def enum3 do
    {Enum.find_value([1, 2], fn x -> if x > 1, do: {:got, x} end),
     Enum.flat_map([1, 2], fn x -> [x, x] end), Enum.take([1, 2, 3], 2), Enum.reverse([1, 2]),
     Enum.count([1, 2]), Enum.member?([1, 2], 2), 3 in [1, 2]}
  end

  def enum4 do
    {Enum.filter([1, 2, 3], fn x -> x > 1 end), Enum.reject([1, 2, 3], fn x -> x > 1 end),
     Enum.any?([1, 2], fn x -> x > 1 end), Enum.all?([1, 2], fn x -> x > 1 end),
     Enum.sum([1, 2, 3]), Enum.uniq([1, 1, 2]), Enum.at([1, 2], 1), Enum.empty?([]),
     Enum.with_index([:a, :b])}
  end

  def enum5 do
    {Enum.into([a: 1], %{}), Enum.group_by([1, 2, 3], fn x -> x > 1 end),
     Enum.split_with([1, 2, 3], fn x -> x > 1 end), Enum.sort([3, 1]), Enum.concat([1], [2]),
     Enum.dedup([1, 1, 2]), Enum.drop_while([1, 2, 3], fn x -> x < 2 end),
     Enum.take_while([1, 2, 3], fn x -> x < 2 end)}
  end

  def ord do
    o = :orddict.store(:b, 2, :orddict.store(:a, 1, :orddict.new()))

    {:orddict.to_list(o), :orddict.fetch(:a, o),
     :ordsets.to_list(:ordsets.add_element(1, :ordsets.from_list([2]))),
     :proplists.get_value(:a, a: 1), :proplists.get_value(:z, [a: 1], :dflt)}
  end

  # reaches a protocol call: reported, not mistranslated
  def chunks, do: Enum.chunk_every([1, 2, 3], 2)
end
