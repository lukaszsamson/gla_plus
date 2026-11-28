# Calls the census of open-source applications still counts as missing,
# one function each; the result on the BEAM is the expected one.
defmodule Fix.C7.S do
  defstruct a: 1, b: 2
end

defmodule Fix.C7 do
  def helper(x, y), do: {x, y}

  def capture_remote do
    f = &Fix.C7.helper/2
    g = &:erlang.is_atom/1
    {f.(1, 2), g.(:a), Enum.map([1, :b], g), is_function(f, 2)}
  end

  def capture_send do
    f = &Process.monitor/1
    me = self()
    pid = spawn(fn -> send(me, :up) end)
    ref = f.(pid)

    receive do
      {:DOWN, ^ref, _, _, _} -> :down
    end
  end

  def exported do
    for {m, f, a} <- [{Fix.C7, :helper, 2}, {Fix.C7, :helper, 3}, {Fix.C7, :nope, 0}],
        do: function_exported?(m, f, a)
  end

  def bifs do
    {Bitwise.bxor(5, 3), :erlang.delete_element(2, {:a, :b, :c}), Integer.to_string(255, 16),
     :erlang.integer_to_list(10, 2), rem(7, 3), :erlang.list_to_tuple([1, 2])}
  end

  def structs do
    s = struct!(Fix.C7.S, a: 5)
    m = %{x: %{y: 1}}
    {s.a, s.b, put_in(m, [:x, :y], 2), pop_in(m, [:x, :y]), "abc" =~ "b"}
  end

  def ets_more do
    t = :ets.new(:t, [:set])
    :ets.insert(t, [{1, :a}, {2, :b}, {3, :a}])
    m = :ets.match(t, {:"$1", :a}) |> Enum.sort()
    c = :ets.select_count(t, [{{:_, :a}, [], [true]}])
    f = :ets.foldl(fn {k, _}, acc -> k + acc end, 0, t)
    true = :ets.match_delete(t, {:_, :a})
    {m, c, f, :ets.tab2list(t)}
  end

  def nodes, do: {Node.self(), :erlang.nodes(), node()}

  def pdict do
    Process.put(:a, 1)
    Process.put(:b, 1)
    {Enum.sort(:erlang.get_keys()), Enum.sort(:erlang.get_keys(1)), Enum.sort(:erlang.get())}
  end

  def sleep, do: Process.sleep(10)

  def pterm do
    :persistent_term.put({:c7, :k}, 5)
    a = :persistent_term.get({:c7, :k})
    b = :persistent_term.get({:c7, :none}, :default)
    :persistent_term.erase({:c7, :k})
    {a, b, :persistent_term.get({:c7, :k}, :gone)}
  end

  def counters do
    c = :counters.new(2, [])
    :counters.add(c, 1, 5)
    :counters.add(c, 1, 2)
    {:counters.get(c, 1), :counters.get(c, 2)}
  end

  def floats, do: {trunc(7 / 2), round(2.5), 1.5 * 2 == 3.0}

  def text(s \\ "AbC-d") do
    {Base.encode16("ab"), to_charlist("ab"), String.downcase(s), String.upcase(s),
     :binary.at(s, 1), :binary.replace(s, "-", "+"), :binary.replace(s, "zz", "+")}
  end

  def md5, do: byte_size(:erlang.md5("abc"))
  def group_leader, do: is_pid(:erlang.group_leader())

  # lists whose tail is not a list
  def improper(tail \\ :t) do
    l = [1, 2 | tail]
    [a | rest] = l
    [b | t] = rest

    {a, b, t, is_list(l), is_list(rest), hd(l), tl(rest), [0 | l] == [0, 1, 2 | :t], [0] ++ l,
     l < [1, 2, 3], l == [1, 2 | :t], [:x | :y],
     try do
       length(l)
     rescue
       ArgumentError -> :badarg
     end}
  end

  # :dict from its own source (it keeps pairs as [key | value]);
  # erlang:phash/2 is stubbed by the scenario
  def dict do
    d = :dict.store(:k, 1, :dict.new())
    d = :dict.append(:l, 2, d)

    {:dict.find(:k, d), :dict.fetch(:k, d), :dict.size(d), :dict.is_key(:z, d),
     Enum.sort(:dict.to_list(:dict.erase(:k, d))), :dict.fold(fn _k, _v, n -> n + 1 end, 0, d)}
  end

  def one_slot(_term, _range), do: 1

  # captures inside a literal
  def tell(pid, msg), do: send(pid, msg)

  def capture_in_list do
    for f <- [&Fix.C7.helper/2, &:erlang.max/2], do: f.(1, 2)
  end

  def capture_in_tuple do
    {f, m} = pick(:a)
    f.(self(), m)

    receive do
      x -> x
    end
  end

  defp pick(:a), do: {&Fix.C7.tell/2, :hello}
  defp pick(other), do: {&Fix.C7.helper/2, other}
end
