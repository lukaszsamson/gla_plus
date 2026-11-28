# Streams, and functions as enumerables: through the Enumerable protocol.
defmodule Fix.Streams do
  def lazy(l \\ [1, 2, 3, 4]) do
    s = l |> Stream.map(&(&1 * 2)) |> Stream.filter(&(&1 > 2))
    {Enum.to_list(s), Enum.take(s, 2), Enum.sum(s), Enum.count(s), Enum.map(s, &(&1 + 1))}
  end

  def unfold(n \\ 3) do
    s =
      Stream.unfold(n, fn
        0 -> nil
        k -> {k, k - 1}
      end)

    {Enum.to_list(s), Enum.take(Stream.unfold(1, fn k -> {k, k * 2} end), 4)}
  end

  def more(l \\ [1, 2, 3, 4, 5]) do
    {l |> Stream.with_index() |> Enum.to_list(), l |> Stream.take(2) |> Enum.to_list(),
     l |> Stream.drop(3) |> Enum.to_list(), l |> Stream.chunk_every(2) |> Enum.to_list(),
     Stream.concat([[1], [2, 3]]) |> Enum.to_list(),
     l |> Stream.take_while(&(&1 < 3)) |> Enum.to_list()}
  end

  # a stream whose function has an effect: not translated (the function is
  # kept inside the stream, where the compiler does not see it called)
  def run(l \\ [1, 2]) do
    me = self()
    l |> Stream.each(fn x -> send(me, x) end) |> Stream.run()
  end
end
