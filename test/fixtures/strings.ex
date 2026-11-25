# Strings as values, function references, node, timer options.
defmodule Fix.Strings do
  def interp(n \\ 3), do: "topic:#{n}" == "topic:" <> "3"
  def parts, do: {"a" <> "b", "n=#{1 + 1}", "atom #{:ok} #{nil}!", to_string(:abc)}

  def eq,
    do:
      {"x#{1}" == "x1", "x#{1}" == "x2", is_binary("a#{:b}"),
       inspect({1, :a}) == inspect({1, :a}), inspect(1) == inspect(2)}

  def key do
    m = %{"user:#{1}" => :one}
    {Map.get(m, "user:" <> "1"), Map.get(m, "user:2")}
  end

  def rng,
    do:
      {Enum.to_list(1..3), Enum.map(1..3, fn x -> x * 2 end),
       Enum.reduce(1..4, 0, fn x, a -> x + a end), Enum.to_list(3..1//-1), Enum.count(%{a: 1})}

  def raise_msg do
    try do
      raise ArgumentError, "bad value #{inspect(7)}"
    rescue
      e in ArgumentError -> is_binary(e.message)
    end
  end
end

defmodule Fix.Misc do
  def helper(a, b), do: {a, b}

  def refs do
    f = &Fix.Misc.helper/2
    g = &Fix.Misc.helper/2

    {f.(1, 2), f == g, Enum.map([1], &Integer.to_string/1) |> is_list(), node(),
     node(self()) == node()}
  end

  def timers do
    t = :erlang.start_timer(1000, self(), :hi, abs: false)
    r = :erlang.cancel_timer(t, async: true, info: false)
    {r, GenServer.whereis(self()) == self()}
  end
end
