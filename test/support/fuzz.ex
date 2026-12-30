defmodule GlaPlus.Fuzz do
  @moduledoc """
  Generated programs for differential testing: the same module is run on
  the BEAM and in the model, and what each statement gave is compared.

  A program is a list of independent statements. Each one is a call of a
  library function with small generated arguments, wrapped so that an
  exception is a value too (`{:error, ExceptionModule}`, `{:throw, v}`,
  `{:exit, v}`). Programs have one outcome on the BEAM by construction,
  so the model must have exactly that one: a difference is a bug of the
  model (or of the generator), not a schedule that was not sampled.

  No floats (`/` is left out), and numbers stay small: the model's
  integers are bounded.
  """
  import StreamData

  # ---------------------------------------------------------------------
  # values, as Elixir terms (written into the program with inspect/2)

  def atom, do: member_of([:a, :b, :ok, nil, true, false])
  def int, do: integer(-3..6)
  def str, do: member_of(["", "a", "ab", "a,b", "Abc", " x ", "12", "b"])
  def scalar, do: one_of([int(), atom(), str()])

  def term(0), do: scalar()

  def term(depth) do
    sub = term(depth - 1)

    frequency([
      {4, scalar()},
      {2, list_of(sub, max_length: 3)},
      {1, map(list_of(sub, max_length: 3), &List.to_tuple/1)},
      {1, map_from(sub)}
    ])
  end

  def ints, do: list_of(int(), max_length: 4)
  def strs, do: list_of(str(), max_length: 3)
  def list, do: list_of(term(1), max_length: 4)
  def amap, do: map_from(term(1))

  # A map with at most one atom among its keys. Maps are enumerated in the
  # order of their keys, and for atoms that is the order in which the
  # atoms were made, which is no property of the program: with two atom
  # keys the BEAM and the model need not agree (see "What a result
  # means").
  defp map_from(value) do
    bind(map_of(one_of([int(), str()]), value, max_length: 2), fn m ->
      frequency([
        {2, constant(m)},
        {3,
         map(tuple({member_of([:a, :b, nil, true]), value}), fn {k, v} -> Map.put(m, k, v) end)}
      ])
    end)
  end

  def kw, do: list_of(tuple({member_of([:a, :b, :c]), term(1)}), max_length: 3)

  # source text of an argument of some kind
  defp src(gen), do: map(gen, &inspect(&1, limit: :infinity, charlists: :as_lists))

  def arg(:int), do: src(int())
  def arg(:nat), do: src(integer(0..4))
  def arg(:pos), do: src(integer(1..3))
  def arg(:atom), do: src(atom())
  def arg(:str), do: src(str())
  def arg(:term), do: src(term(2))
  def arg(:ints), do: src(ints())
  def arg(:strs), do: src(strs())
  def arg(:list), do: src(list())
  def arg(:lists), do: src(list_of(list(), max_length: 3))
  def arg(:map), do: src(amap())
  def arg(:kw), do: src(kw())
  def arg(:key), do: src(one_of([atom(), int()]))
  def arg(:tuple), do: src(map(list_of(term(1), max_length: 3), &List.to_tuple/1))

  def arg(:pairs),
    do: src(list_of(tuple({one_of([atom(), int()]), term(1)}), max_length: 3))

  def arg(:range) do
    one_of([
      map(tuple({integer(-1..3), integer(-1..4)}), fn {a, b} -> "#{a}..#{b}//1" end),
      map(tuple({integer(0..4), integer(0..4), member_of([1, 2, -1])}), fn {a, b, s} ->
        "#{a}..#{b}//#{s}"
      end)
    ])
  end

  # (not more than one atom: see map_from/1)
  def arg(:mapset) do
    elements =
      bind(list_of(one_of([int(), str(), list_of(int(), max_length: 2)]), max_length: 3), fn l ->
        frequency([{1, constant(l)}, {1, map(atom(), &[&1 | l])}])
      end)

    map(src(elements), &"MapSet.new(#{&1})")
  end

  # anything Enum takes
  def arg(:enum),
    do:
      frequency([
        {5, arg(:list)},
        {2, arg(:ints)},
        {2, arg(:map)},
        {2, arg(:range)},
        {1, arg(:mapset)}
      ])

  def arg(:fun1) do
    member_of([
      "fn x -> x end",
      "fn x -> {x, x} end",
      "fn x -> [x] end",
      "fn x -> x + 1 end",
      "fn x -> x == :a end",
      "fn x -> is_integer(x) end",
      "fn x -> x > 1 end",
      "fn x -> is_atom(x) and x end",
      "&is_binary/1",
      "&is_list/1",
      "fn {k, _v} -> k end",
      "fn x -> elem(x, 0) end",
      "fn x -> hd(x) end",
      "fn _ -> nil end",
      "fn x -> throw(x) end"
    ])
  end

  def arg(:fun2) do
    member_of([
      "fn x, acc -> [x | acc] end",
      "fn x, acc -> x + acc end",
      "fn x, acc -> {x, acc} end",
      "fn _x, acc -> acc end",
      "fn x, _acc -> x end",
      "fn x, acc -> if x == acc, do: throw(:same), else: x end",
      "&max/2",
      "&</2"
    ])
  end

  def arg(:reducer) do
    member_of([
      "fn x, acc -> {:cont, [x | acc]} end",
      "fn x, acc -> if x == :a or x == 2, do: {:halt, acc}, else: {:cont, [x | acc]} end",
      "fn x, _acc -> {:halt, x} end"
    ])
  end

  # ---------------------------------------------------------------------
  # calls: a template with %1, %2, ... and the kinds of its arguments

  @calls [
    # Kernel
    {"%1 + %2", [:term, :int]},
    {"%1 - %2", [:int, :int]},
    {"%1 * %2", [:int, :int]},
    {"div(%1, %2)", [:int, :int]},
    {"rem(%1, %2)", [:int, :int]},
    {"abs(%1)", [:term]},
    {"-(%1)", [:term]},
    {"%1 == %2", [:term, :term]},
    {"%1 === %2", [:term, :term]},
    {"%1 != %2", [:term, :term]},
    {"%1 < %2", [:term, :term]},
    {"%1 <= %2", [:term, :term]},
    {"%1 > %2", [:term, :term]},
    {"max(%1, %2)", [:term, :term]},
    {"min(%1, %2)", [:term, :term]},
    {"hd(%1)", [:term]},
    {"tl(%1)", [:term]},
    {"length(%1)", [:term]},
    {"elem(%1, %2)", [:tuple, :nat]},
    {"put_elem(%1, %2, %3)", [:tuple, :nat, :term]},
    {"tuple_size(%1)", [:term]},
    {"map_size(%1)", [:term]},
    {"byte_size(%1)", [:term]},
    {"%1 ++ %2", [:list, :term]},
    {"%1 -- %2", [:list, :list]},
    {"%1 in %2", [:term, :list]},
    {"%1 <> %2", [:str, :str]},
    {"(fn x -> %1 <> x end).(%2)", [:str, :term]},
    {"is_atom(%1)", [:term]},
    {"is_binary(%1)", [:term]},
    {"is_boolean(%1)", [:term]},
    {"is_integer(%1)", [:term]},
    {"is_list(%1)", [:term]},
    {"is_map(%1)", [:term]},
    {"is_nil(%1)", [:term]},
    {"is_tuple(%1)", [:term]},
    {"is_map_key(%1, %2)", [:map, :key]},
    {"not %1", [:term]},
    {"%1 and %2", [:term, :term]},
    {"%1 or %2", [:term, :term]},
    {"%1 && %2", [:term, :term]},
    {"%1 || %2", [:term, :term]},
    {"to_string(%1)", [:term]},
    {"inspect(%1)", [:term]},
    {"binary_part(%1, %2, %3)", [:str, :nat, :nat]},
    {"if %1, do: %2, else: %3", [:term, :term, :term]},
    {"case %1 do [h | t] -> {h, t}; {a, b} -> [a, b]; %{a: v} -> v; x when is_integer(x) -> x + 1; other -> {:other, other} end",
     [:term]},
    {"with {:ok, x} <- %1, [y | _] <- x, do: y", [:term]},
    {"for x <- %1, is_integer(x), y <- %2, x != y, do: {x, y}", [:list, :list]},
    {"for {k, v} <- %1, into: %{}, do: {v, k}", [:map]},
    {"%{%1 | a: %2}", [:map, :term]},
    {"(%1).a", [:map]},
    {"(%1)[%2]", [:map, :key]},
    {"(%1)[%2]", [:kw, :atom]},
    {"get_in(%1, [%2, %3])", [:map, :key, :key]},
    {"put_in(%1, [%2], %3)", [:map, :key, :term]},
    {"update_in(%1, [%2], %3)", [:map, :key, :fun1]},
    {"raise ArgumentError, %1", [:str]},
    {"throw(%1)", [:term]},
    {"exit(%1)", [:term]},
    {"Kernel.then(%1, %2)", [:term, :fun1]},
    # Enum
    {"Enum.map(%1, %2)", [:enum, :fun1]},
    {"Enum.filter(%1, %2)", [:enum, :fun1]},
    {"Enum.reject(%1, %2)", [:enum, :fun1]},
    {"Enum.flat_map(%1, %2)", [:enum, :fun1]},
    {"Enum.each(%1, %2)", [:enum, :fun1]},
    {"Enum.find(%1, %2)", [:enum, :fun1]},
    {"Enum.find_index(%1, %2)", [:enum, :fun1]},
    {"Enum.find_value(%1, %2)", [:enum, :fun1]},
    {"Enum.any?(%1, %2)", [:enum, :fun1]},
    {"Enum.all?(%1, %2)", [:enum, :fun1]},
    {"Enum.count(%1, %2)", [:enum, :fun1]},
    {"Enum.group_by(%1, %2)", [:enum, :fun1]},
    {"Enum.map_join(%1, %2, %3)", [:enum, :str, :fun1]},
    {"Enum.sort_by(%1, %2)", [:enum, :fun1]},
    {"Enum.min_by(%1, %2)", [:enum, :fun1]},
    {"Enum.max_by(%1, %2)", [:enum, :fun1]},
    {"Enum.uniq_by(%1, %2)", [:enum, :fun1]},
    {"Enum.split_with(%1, %2)", [:enum, :fun1]},
    {"Enum.take_while(%1, %2)", [:enum, :fun1]},
    {"Enum.drop_while(%1, %2)", [:enum, :fun1]},
    {"Enum.partition(%1, %2)", [:enum, :fun1]},
    {"Enum.frequencies_by(%1, %2)", [:enum, :fun1]},
    {"Enum.into(%1, %{}, %2)", [:enum, :fun1]},
    {"Enum.reduce(%1, %2, %3)", [:enum, :term, :fun2]},
    {"Enum.reduce(%1, %2)", [:enum, :fun2]},
    {"Enum.reduce_while(%1, [], %2)", [:enum, :reducer]},
    {"Enum.scan(%1, %2)", [:enum, :fun2]},
    {"Enum.map_reduce(%1, %2, fn x, acc -> {{x, acc}, x} end)", [:enum, :term]},
    {"Enum.zip_with(%1, %2, fn a, b -> {b, a} end)", [:enum, :enum]},
    {"Enum.sort(%1, %2)", [:enum, :fun2]},
    {"Enum.count(%1)", [:enum]},
    {"Enum.sum(%1)", [:enum]},
    {"Enum.reverse(%1)", [:enum]},
    {"Enum.sort(%1)", [:enum]},
    {"Enum.sort(%1, :desc)", [:enum]},
    {"Enum.uniq(%1)", [:enum]},
    {"Enum.dedup(%1)", [:enum]},
    {"Enum.to_list(%1)", [:enum]},
    {"Enum.empty?(%1)", [:enum]},
    {"Enum.min(%1)", [:enum]},
    {"Enum.max(%1)", [:enum]},
    {"Enum.min_max(%1)", [:enum]},
    {"Enum.frequencies(%1)", [:enum]},
    {"Enum.with_index(%1)", [:enum]},
    {"Enum.with_index(%1, %2)", [:enum, :int]},
    {"Enum.join(%1)", [:enum]},
    {"Enum.join(%1, %2)", [:enum, :str]},
    {"Enum.concat(%1)", [:lists]},
    {"Enum.concat(%1, %2)", [:enum, :enum]},
    {"Enum.zip(%1, %2)", [:enum, :enum]},
    {"Enum.unzip(%1)", [:pairs]},
    {"Enum.member?(%1, %2)", [:enum, :term]},
    {"Enum.take(%1, %2)", [:enum, :int]},
    {"Enum.drop(%1, %2)", [:enum, :int]},
    {"Enum.at(%1, %2)", [:enum, :int]},
    {"Enum.at(%1, %2, %3)", [:enum, :int, :atom]},
    {"Enum.fetch(%1, %2)", [:enum, :int]},
    {"Enum.fetch!(%1, %2)", [:enum, :int]},
    {"Enum.split(%1, %2)", [:enum, :int]},
    {"Enum.slice(%1, %2, %3)", [:enum, :nat, :nat]},
    {"Enum.slice(%1, %2)", [:enum, :range]},
    {"Enum.chunk_every(%1, %2)", [:enum, :pos]},
    {"Enum.chunk_every(%1, %2, %3, :discard)", [:enum, :pos, :pos]},
    {"Enum.take_every(%1, %2)", [:enum, :nat]},
    {"Enum.intersperse(%1, %2)", [:enum, :term]},
    {"Enum.into(%1, %2)", [:pairs, :map]},
    {"Enum.into(%1, [])", [:enum]},
    {"Enum.into(%1, MapSet.new())", [:enum]},
    {"Enum.product(%1)", [:ints]},
    {"Enum.zip([%1, %2, %3])", [:list, :ints, :list]},
    # List
    {"List.first(%1)", [:list]},
    {"List.last(%1)", [:list]},
    {"List.last(%1, %2)", [:list, :term]},
    {"List.flatten(%1)", [:term]},
    {"List.delete(%1, %2)", [:list, :term]},
    {"List.delete_at(%1, %2)", [:list, :int]},
    {"List.insert_at(%1, %2, %3)", [:list, :int, :term]},
    {"List.replace_at(%1, %2, %3)", [:list, :int, :term]},
    {"List.update_at(%1, %2, %3)", [:list, :int, :fun1]},
    {"List.wrap(%1)", [:term]},
    {"List.duplicate(%1, %2)", [:term, :nat]},
    {"List.to_tuple(%1)", [:list]},
    {"List.foldl(%1, %2, %3)", [:list, :term, :fun2]},
    {"List.foldr(%1, %2, %3)", [:list, :term, :fun2]},
    {"List.keyfind(%1, %2, 0)", [:pairs, :key]},
    {"List.keymember?(%1, %2, 0)", [:pairs, :key]},
    {"List.keydelete(%1, %2, 0)", [:pairs, :key]},
    {"List.keystore(%1, %2, 0, {%2, %3})", [:pairs, :key, :term]},
    {"List.keyreplace(%1, %2, 0, {%2, %3})", [:pairs, :key, :term]},
    {"List.keysort(%1, 0)", [:pairs]},
    {"List.zip(%1)", [:lists]},
    {"List.starts_with?(%1, %2)", [:list, :list]},
    {"List.pop_at(%1, %2)", [:list, :int]},
    {":lists.reverse(%1)", [:term]},
    {":lists.sort(%1)", [:list]},
    {":lists.usort(%1)", [:list]},
    {":lists.member(%1, %2)", [:term, :list]},
    {":lists.keyfind(%1, 1, %2)", [:key, :pairs]},
    {":lists.nth(%1, %2)", [:nat, :list]},
    {":lists.seq(%1, %2)", [:int, :int]},
    {":lists.sum(%1)", [:list]},
    {":lists.append(%1)", [:lists]},
    {":lists.flatten(%1)", [:term]},
    {":lists.last(%1)", [:list]},
    {":lists.delete(%1, %2)", [:term, :list]},
    {":lists.zip(%1, %2)", [:list, :list]},
    {":lists.duplicate(%1, %2)", [:nat, :term]},
    {":lists.max(%1)", [:list]},
    # Map
    {"Map.get(%1, %2)", [:map, :key]},
    {"Map.get(%1, %2, %3)", [:map, :key, :term]},
    {"Map.get_lazy(%1, %2, fn -> :lazy end)", [:map, :key]},
    {"Map.fetch(%1, %2)", [:map, :key]},
    {"Map.fetch!(%1, %2)", [:map, :key]},
    {"Map.put(%1, %2, %3)", [:map, :key, :term]},
    {"Map.put_new(%1, %2, %3)", [:map, :key, :term]},
    {"Map.delete(%1, %2)", [:map, :key]},
    {"Map.has_key?(%1, %2)", [:map, :key]},
    {"Map.keys(%1)", [:map]},
    {"Map.values(%1)", [:map]},
    {"Map.to_list(%1)", [:map]},
    {"Map.merge(%1, %2)", [:map, :map]},
    {"Map.merge(%1, %2, fn _k, a, b -> {a, b} end)", [:map, :map]},
    {"Map.update(%1, %2, %3, %4)", [:map, :key, :term, :fun1]},
    {"Map.update!(%1, %2, %3)", [:map, :key, :fun1]},
    {"Map.pop(%1, %2)", [:map, :key]},
    {"Map.pop(%1, %2, %3)", [:map, :key, :term]},
    {"Map.take(%1, %2)", [:map, :list]},
    {"Map.drop(%1, %2)", [:map, :list]},
    {"Map.split(%1, %2)", [:map, :list]},
    {"Map.new(%1)", [:pairs]},
    {"Map.new(%1, %2)", [:enum, :fun1]},
    {"Map.filter(%1, fn {k, _v} -> is_atom(k) end)", [:map]},
    {"Map.reject(%1, fn {_k, v} -> is_integer(v) end)", [:map]},
    {"Map.replace(%1, %2, %3)", [:map, :key, :term]},
    {"Map.replace!(%1, %2, %3)", [:map, :key, :term]},
    {"Map.equal?(%1, %2)", [:map, :map]},
    {"Map.get_and_update(%1, %2, fn v -> {v, [v]} end)", [:map, :key]},
    {"Map.from_keys(%1, %2)", [:list, :term]},
    {":maps.get(%1, %2)", [:key, :map]},
    {":maps.find(%1, %2)", [:key, :map]},
    {":maps.is_key(%1, %2)", [:key, :map]},
    {":maps.keys(%1)", [:term]},
    {":maps.to_list(%1)", [:map]},
    {":maps.from_list(%1)", [:pairs]},
    {":maps.remove(%1, %2)", [:key, :map]},
    {":maps.merge(%1, %2)", [:map, :term]},
    {":maps.put(%1, %2, %3)", [:key, :term, :map]},
    {":maps.size(%1)", [:map]},
    # Keyword
    {"Keyword.get(%1, %2)", [:kw, :atom]},
    {"Keyword.get(%1, %2, %3)", [:kw, :atom, :term]},
    {"Keyword.fetch(%1, %2)", [:kw, :atom]},
    {"Keyword.fetch!(%1, %2)", [:kw, :atom]},
    {"Keyword.put(%1, %2, %3)", [:kw, :atom, :term]},
    {"Keyword.put_new(%1, %2, %3)", [:kw, :atom, :term]},
    {"Keyword.delete(%1, %2)", [:kw, :atom]},
    {"Keyword.keys(%1)", [:kw]},
    {"Keyword.values(%1)", [:kw]},
    {"Keyword.merge(%1, %2)", [:kw, :kw]},
    {"Keyword.has_key?(%1, %2)", [:kw, :atom]},
    {"Keyword.pop(%1, %2)", [:kw, :atom]},
    {"Keyword.take(%1, [:a, :c])", [:kw]},
    {"Keyword.drop(%1, [:a, :c])", [:kw]},
    {"Keyword.get_values(%1, %2)", [:kw, :atom]},
    {"Keyword.keyword?(%1)", [:term]},
    {"Keyword.split(%1, [:b])", [:kw]},
    {"Keyword.update(%1, %2, %3, %4)", [:kw, :atom, :term, :fun1]},
    {"Keyword.new(%1)", [:pairs]},
    # Tuple
    {"Tuple.to_list(%1)", [:tuple]},
    {"Tuple.insert_at(%1, %2, %3)", [:tuple, :nat, :term]},
    {"Tuple.delete_at(%1, %2)", [:tuple, :nat]},
    {"Tuple.duplicate(%1, %2)", [:term, :nat]},
    {"Tuple.sum({%1, %2})", [:int, :int]},
    # MapSet
    {"MapSet.member?(%1, %2)", [:mapset, :term]},
    {"MapSet.put(%1, %2) |> MapSet.to_list() |> Enum.sort()", [:mapset, :term]},
    {"MapSet.delete(%1, %2) |> MapSet.to_list() |> Enum.sort()", [:mapset, :term]},
    {"MapSet.union(%1, %2) |> MapSet.to_list() |> Enum.sort()", [:mapset, :mapset]},
    {"MapSet.intersection(%1, %2) |> MapSet.to_list() |> Enum.sort()", [:mapset, :mapset]},
    {"MapSet.difference(%1, %2) |> MapSet.to_list() |> Enum.sort()", [:mapset, :mapset]},
    {"MapSet.size(%1)", [:mapset]},
    {"MapSet.subset?(%1, %2)", [:mapset, :mapset]},
    {"MapSet.disjoint?(%1, %2)", [:mapset, :mapset]},
    {"MapSet.equal?(%1, %2)", [:mapset, :mapset]},
    # Integer, Atom
    {"Integer.to_string(%1)", [:term]},
    {"Integer.parse(%1)", [:str]},
    {"Integer.digits(%1)", [:int]},
    {"Integer.undigits(%1)", [:ints]},
    {"Integer.is_even(%1)", [:int]},
    {"Integer.mod(%1, %2)", [:int, :int]},
    {"Integer.floor_div(%1, %2)", [:int, :int]},
    {"Integer.pow(%1, %2)", [:int, :nat]},
    {"Integer.gcd(%1, %2)", [:int, :int]},
    {"Atom.to_string(%1)", [:term]},
    {"String.to_integer(%1)", [:str]},
    {"is_function(%1, 1)", [:fun1]},
    # String
    {"String.length(%1)", [:str]},
    {"String.upcase(%1)", [:str]},
    {"String.reverse(%1)", [:str]},
    {"String.trim(%1)", [:str]},
    {"URI.parse(%1)", [:str]},
    {"URI.parse(\"http://u@Host.example:80\" <> %1)", [:str]},
    {"URI.parse(\"//[::1]:\" <> %1 <> \"?q#\" <> %2)", [:str, :str]},
    {"URI.to_string(URI.parse(\"https://example.com:8443/\" <> %1))", [:str]},
    {"URI.encode(%1)", [:str]},
    {"URI.decode(%1)", [:str]},
    {"URI.encode_www_form(%1)", [:str]},
    {"URI.decode_query(%1 <> \"=1&b=\" <> %2)", [:str, :str]},
    {"String.split(%1, %2)", [:str, :str]},
    {"String.split(%1)", [:str]},
    {"String.split(%1, %2, trim: true)", [:str, :str]},
    {"String.split(%1, %2, parts: %3)", [:str, :str, :pos]},
    {"String.replace_prefix(%1, %2, %3)", [:str, :str, :str]},
    {"String.replace_suffix(%1, %2, %3)", [:str, :str, :str]},
    {"String.slice(%1, %2, %3)", [:str, :int, :nat]},
    {"String.pad_leading(%1, %2)", [:str, :nat]},
    {"String.replace(%1, %2, %3)", [:str, :str, :str]},
    {"String.contains?(%1, %2)", [:str, :str]},
    {"String.starts_with?(%1, %2)", [:str, :str]},
    {"String.ends_with?(%1, %2)", [:str, :str]},
    {"String.slice(%1, %2, %3)", [:str, :nat, :nat]},
    {"String.at(%1, %2)", [:str, :int]},
    {"String.duplicate(%1, %2)", [:str, :nat]},
    {"String.first(%1)", [:str]},
    {"String.last(%1)", [:str]},
    {"String.graphemes(%1)", [:str]},
    {"String.codepoints(%1)", [:str]},
    {"String.to_charlist(%1)", [:str]},
    {"String.pad_leading(%1, %2, \"0\")", [:str, :nat]},
    {"String.pad_trailing(%1, %2)", [:str, :nat]},
    {"String.split_at(%1, %2)", [:str, :int]},
    {"String.trim_leading(%1, %2)", [:str, :str]},
    {"String.capitalize(%1)", [:str]},
    {"String.valid?(%1)", [:term]},
    {"List.to_string(%1)", [:strs]},
    {"IO.iodata_to_binary(%1)", [:strs]},
    {":erlang.iolist_size(%1)", [:strs]},
    {":erlang.binary_to_list(%1)", [:str]},
    {":erlang.list_to_binary(%1)", [:term]},
    {":erlang.atom_to_binary(%1)", [:term]},
    {":erlang.integer_to_binary(%1)", [:term]},
    {":erlang.binary_to_integer(%1)", [:str]},
    {":erlang.tuple_to_list(%1)", [:term]},
    {":erlang.list_to_tuple(%1)", [:term]},
    {":erlang.element(%1, %2)", [:nat, :tuple]},
    {":erlang.setelement(%1, %2, %3)", [:nat, :tuple, :term]},
    {":erlang.append_element(%1, %2)", [:tuple, :term]},
    {":erlang.phash2(%1, 1)", [:term]},
    # binaries and matching
    {"(fn <<a, rest::binary>> -> {a, rest}; other -> other end).(%1)", [:term]},
    {"<<%1::8, %2::binary>>", [:nat, :str]},
    {"(fn <<a::16, b::binary>> -> {a, b}; b -> byte_size(b) end).(%1)", [:str]},
    {"(fn [a, b | t] -> {a, b, t}; [a] -> a; [] -> :none; %{} = m when map_size(m) > 1 -> :big; _ -> :other end).(%1)",
     [:term]},
    {"(fn %{a: a, b: b} -> {a, b}; %{a: a} -> a; {x, y} when x < y -> :lt; {_, _} -> :ge; _ -> :other end).(%1)",
     [:term]}
  ]

  def calls, do: @calls

  @doc "Draw a reproducible sample with the same size progression as Enum.take/2."
  def sample(data, count, seed) when is_integer(count) and count >= 0 do
    # Enumerable seeds from the clock. Seed the whole list once so fixed_list
    # splits the seed for each draw, even after the size stops growing.
    for(i <- 1..count//1, do: resize(data, min(i, 100)))
    |> fixed_list()
    |> seeded(seed)
    |> Enum.at(0)
  end

  @doc "One statement: the source of a call with generated arguments."
  def statement(calls \\ @calls) do
    bind(member_of(calls), fn {template, kinds} ->
      map(fixed_list(Enum.map(kinds, &arg/1)), fn args ->
        args
        |> Enum.with_index(1)
        |> Enum.reduce(template, fn {a, i}, t -> String.replace(t, "%#{i}", a) end)
      end)
    end)
  end

  @doc "The source of a module `name` whose `run/0` gives the list of what each statement gave."
  def module(name, statements, helpers \\ "") do
    funs =
      statements
      |> Enum.with_index()
      |> Enum.map_join("\n", fn {s, i} ->
        """
          def s#{i} do
            {:ok, (#{s})}
          rescue
            e -> {:error, e.__struct__}
          catch
            kind, value -> {kind, value}
          end
        """
      end)

    calls = Enum.map_join(0..(length(statements) - 1)//1, ", ", &"s#{&1}()")

    """
    defmodule #{inspect(name)} do
      require Integer
    #{helpers}
    #{funs}
      def run, do: [#{calls}]
    end
    """
  end

  @doc """
  Runs the statements on the BEAM and in the model. Returns one entry
  per statement: `:same`, `{:different, beam, model}` or
  `{:unsupported, reason}`. With `choices: true`, compare each statement
  in its own BEAM process and as an indexed alternative in the model.
  For independent, deterministic calls, `bisect: true` retries failed
  batches in halves so one unsupported statement need not force a
  separate TLC run for every other statement.
  """
  def compare(statements, opts \\ []) do
    helpers = Keyword.get(opts, :helpers, "")
    pick = (opts[:named] != nil or opts[:choices] == true) and length(statements) > 1
    helpers = if pick, do: helpers <> choices(length(statements)), else: helpers

    # The name appears in both source locations and trace values. Give
    # the same input the same name when comparing two test runs.
    id =
      if System.get_env("GLA_CHECKS") do
        <<id::96, _::binary>> =
          :crypto.hash(:sha256, :erlang.term_to_binary({helpers, statements}))

        id
      else
        System.unique_integer([:positive])
      end

    name = Module.concat(GlaPlus.FuzzProgram, "M#{id}")
    dir = Path.join([GlaPlus.TLC.work_dir(), "fuzz"])
    File.mkdir_p!(dir)
    path = Path.join(dir, "m#{id}.ex")
    File.write!(path, module(name, statements, helpers))

    Code.put_compiler_option(:ignore_module_conflict, true)

    # (the generated code is full of expressions the compiler knows will
    # fail, and says so)
    # (and in a process of its own: Elixir 1.19's type checker crashes on
    # some of them, `{Tuple.insert_at({}, 4, %{1 => 2})}` for one, and
    # takes the process that asked with it)
    {pid, ref} =
      spawn_monitor(fn ->
        Code.with_diagnostics(fn -> GlaPlus.Loader.compile_file(path) end)
      end)

    compiled =
      receive do
        {:DOWN, ^ref, :process, ^pid, :normal} -> :ok
        {:DOWN, ^ref, :process, ^pid, reason} -> {:crashed, reason}
      end

    if pick and compiled == :ok do
      compare_choices(name, path, statements, opts)
    else
      compared(compiled, name, path, statements, opts)
    end
  end

  # Each choice starts in the initial state with the original bounds.
  # Keep its index in the result, even if two programs agree.
  defp choices(count) do
    indices = Enum.to_list(0..(count - 1))

    """
      def pick do
        case GlaPlus.Model.choose(#{inspect(indices)}) do
          #{Enum.map_join(indices, "\n", &"#{&1} -> {#{&1}, s#{&1}()}")}
        end
      end
    """
  end

  defp compare_choices(name, path, statements, opts) do
    beam =
      for i <- 0..(length(statements) - 1) do
        result = on_beam(name, :"s#{i}")
        # The linked supervisor may still be shutting down when the
        # process that started it has returned its result.
        if opts[:named], do: await_exit(opts[:named])
        {i, result}
      end

    case in_model(name, path, Keyword.put(opts, :race, true), :pick) do
      {:any, results} ->
        outcomes = Enum.group_by(results, fn {i, _} -> i end, &elem(&1, 1))

        if map_size(outcomes) != length(beam) do
          raise "#{path}: expected an outcome per program, got #{inspect(results)}"
        end

        for {i, real} <- beam do
          case Map.fetch!(outcomes, i) do
            [^real] ->
              :same

            [model] ->
              {:different, real, model}

            models ->
              if opts[:race] == true and real in models,
                do: :same,
                else: {:different, real, {:outcomes, models}}
          end
        end

      # one program stopped the whole run (unsupported, a bound, a limit):
      # each one alone, so that it is named and the others are still compared
      _ ->
        Enum.flat_map(statements, &compare([&1], opts))
    end
  end

  defp await_exit(registered) do
    if pid = Process.whereis(registered) do
      ref = Process.monitor(pid)

      receive do
        {:DOWN, ^ref, :process, ^pid, _} -> :ok
      after
        10_000 -> raise "#{registered} did not stop between programs"
      end
    end
  end

  defp compared({:crashed, _reason}, _name, _path, [_], _opts),
    do: [{:unsupported, "the compiler (Elixir #{System.version()}) crashes on this statement"}]

  defp compared({:crashed, _reason}, _name, _path, statements, opts),
    do: retry(statements, opts)

  defp compared(:ok, name, path, statements, opts) do
    beam =
      if opts[:parallel_beam],
        do: isolated_on_beam(name, length(statements)),
        else: on_beam(name)

    case in_model(name, path, opts) do
      {:ok, ^beam} ->
        Enum.map(statements, fn _ -> :same end)

      # (`race: true`: the BEAM's outcome has to be one of the model's)
      {:any, outcomes} ->
        if beam in outcomes,
          do: Enum.map(statements, fn _ -> :same end),
          else: [{:different, beam, {:none_of, outcomes}}]

      {:ok, model} when length(model) == length(beam) ->
        for {b, m} <- Enum.zip(beam, model), do: if(b == m, do: :same, else: {:different, b, m})

      other when length(statements) == 1 ->
        case other do
          {:ok, model} -> [{:different, beam, model}]
          {:unsupported, reason} -> [{:unsupported, reason}]
          {:failed, text} -> [{:different, hd(beam), {:model_failed, text}}]
        end

      # One statement stopped the whole run.
      _ ->
        retry(statements, opts)
    end
  end

  defp retry(statements, opts) do
    # With one failing statement among four, two halves and two
    # singletons already cost as many checks as four singletons.
    if opts[:bisect] && length(statements) > 4 do
      {left, right} = Enum.split(statements, div(length(statements), 2))
      compare(left, opts) ++ compare(right, opts)
    else
      Enum.flat_map(statements, &compare([&1], opts))
    end
  end

  # These are the same s0(), s1(), ... that run/0 calls. Collect them
  # in program order and finish every real wait before starting TLC.
  defp isolated_on_beam(name, count) do
    0..(count - 1)//1
    |> Task.async_stream(fn i -> apply(name, :"s#{i}", []) end,
      max_concurrency: 8,
      timeout: 10_000
    )
    |> Enum.map(fn {:ok, result} -> result end)
  end

  defp on_beam(name, fun \\ :run) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(name, fun, [])}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
      {:DOWN, ^ref, :process, ^pid, reason} -> [{:crashed, reason}]
    after
      # a generated program that waits for ever is the generator's mistake
      10_000 ->
        Process.exit(pid, :kill)
        raise "the generated program did not finish on the BEAM: #{inspect(name)}"
    end
  end

  defp in_model(name, path, opts, fun \\ :run) do
    r =
      GlaPlus.Check.run(
        Map.merge(Keyword.get(opts, :scenario, %{}), %{
          name: "fuzz_#{name |> Module.split() |> List.last()}",
          files: [path],
          clients: [c1: {name, fun, []}],
          bounds:
            Map.merge(
              %{
                max_mailbox: 4,
                min_int: -100_000,
                max_int: 100_000,
                max_timer_fires: 0,
                max_stack: 32
              },
              Keyword.get(opts, :bounds, %{})
            ),
          props: "scenarios/results_props.tla",
          observe: true,
          timeout: 120
        })
      )

    # A program in which a process ends with an exit on purpose has no run
    # without one: the check calls that vacuous. Its outcomes are still
    # all of them.
    r =
      case r do
        %{kind: :inconclusive, reason: "vacuous" <> _, terminals: [_ | _]} -> %{r | kind: :pass}
        r -> r
      end

    case r do
      %{kind: :pass, terminals: [obs]} ->
        case GlaPlus.TLC.Value.get(obs, {:mv, "c1"}) do
          ["ok", v] -> {:ok, GlaPlus.TLC.Value.to_elixir(v)}
          other -> {:failed, inspect(other)}
        end

      # more than one outcome where the BEAM has one
      %{kind: :pass, terminals: several} when is_list(several) ->
        outcomes =
          for obs <- several do
            case GlaPlus.TLC.Value.get(obs, {:mv, "c1"}) do
              ["ok", v] -> GlaPlus.TLC.Value.to_elixir(v)
              other -> other
            end
          end

        if opts[:race],
          do: {:any, outcomes},
          else: {:failed, "#{length(several)} outcomes: " <> inspect(outcomes, limit: 60)}

      %{kind: :unsupported, reason: reason} ->
        {:unsupported, reason}

      r ->
        {:failed, r |> GlaPlus.Check.format() |> String.slice(0, 400)}
    end
  end
end
