# Streams whose functions have effects: the effect happens when the
# stream is enumerated, in the process that enumerates it.
defmodule Fix.LazyFx do
  # (the message is sent, then the value is the function's)
  defp sent(_message, value), do: value

  defp two do
    {receive(do: (a -> a)), receive(do: (b -> b))}
  end

  # as Kino.Control.stream/1 and SweetXml: the messages a process gets
  def resource do
    me = self()
    spawn(fn -> for i <- 1..3, do: send(me, {:ev, i}) end)

    list =
      Stream.resource(
        fn -> 0 end,
        fn n ->
          receive do
            {:ev, i} -> {[i], n + 1}
          after
            100 -> {:halt, n}
          end
        end,
        fn n -> send(me, {:closed, n}) end
      )
      |> Enum.take(2)

    {list, receive(do: ({:closed, n} -> n))}
  end

  def map do
    me = self()
    list = [1, 2] |> Stream.map(fn x -> sent(send(me, {:seen, x}), x * 2) end) |> Enum.to_list()
    {list, two()}
  end

  def each_run do
    me = self()
    Stream.each([1, 2], fn x -> send(me, x) end) |> Stream.run()
    two()
  end

  # nothing happens until the stream is enumerated
  def lazy do
    me = self()
    stream = Stream.map([1, 2], fn x -> send(me, x) end)
    before = receive(do: (x -> x), after: (0 -> :nothing))
    {before, Enum.to_list(stream), two()}
  end

  def filter_take do
    me = self()

    list =
      1..10
      |> Stream.filter(fn x -> sent(send(me, {:asked, x}), rem(x, 2) == 0) end)
      |> Enum.take(1)

    {list, two(), receive(do: (x -> x), after: (0 -> :no_third))}
  end

  def flat_map do
    me = self()
    list = [1, 2] |> Stream.flat_map(fn x -> sent(send(me, x), [x, x]) end) |> Enum.to_list()
    {list, two()}
  end

  # a server is asked for every element
  def transform do
    me = self()

    pid =
      spawn(fn ->
        for _ <- 1..2 do
          receive do
            {:ask, x} -> send(me, {:answer, x + 1})
          end
        end
      end)

    list =
      [1, 2, 3]
      |> Stream.transform(
        fn -> 0 end,
        fn x, acc ->
          if acc < 2 do
            send(pid, {:ask, x})
            {[receive(do: ({:answer, y} -> y))], acc + 1}
          else
            {:halt, acc}
          end
        end,
        fn acc -> send(me, {:done, acc}) end
      )
      |> Enum.to_list()

    {list, receive(do: ({:done, n} -> n))}
  end

  def transform3 do
    me = self()

    list =
      [1, 2]
      |> Stream.transform(0, fn x, acc -> sent(send(me, x), {[x + acc], acc + 1}) end)
      |> Enum.to_list()

    {list, two()}
  end

  def repeatedly do
    me = self()
    spawn(fn -> for i <- 1..2, do: send(me, i) end)
    Stream.repeatedly(fn -> receive(do: (x -> x)) end) |> Enum.take(2)
  end

  def unfold do
    me = self()

    list =
      Stream.unfold(1, fn n -> if n < 3, do: sent(send(me, n), {n, n + 1}) end) |> Enum.to_list()

    {list, two()}
  end

  def comprehension do
    me = self()
    list = for y <- Stream.map([1, 2], fn x -> sent(send(me, x), x + 1) end), do: y * 10
    {list, two()}
  end

  def reduce_and_each do
    me = self()
    stream = Stream.map([1, 2], fn x -> sent(send(me, x), x) end)
    sum = Enum.reduce(stream, 0, &(&1 + &2))
    first = two()
    Enum.each(stream, fn x -> send(me, {:again, x}) end)
    {sum, first, two(), two()}
  end

  def two_stages do
    me = self()

    list =
      [1, 2]
      |> Stream.map(fn x -> sent(send(me, {:a, x}), x) end)
      |> Stream.map(fn x -> sent(send(me, {:b, x}), x) end)
      |> Enum.to_list()

    {list, two(), two()}
  end

  def with_index_chunk do
    me = self()

    [1, 2, 3]
    |> Stream.map(fn x -> sent(send(me, x), x) end)
    |> Stream.with_index()
    |> Stream.chunk_every(2)
    |> Enum.to_list()
  end

  # the function fails in the middle: the stream's after function runs
  def raise_in_stream do
    me = self()

    r =
      try do
        [1, 2]
        |> Stream.transform(
          fn -> :acc end,
          fn x, acc -> if x == 2, do: raise("stop"), else: sent(send(me, x), {[x], acc}) end,
          fn _ -> send(me, :after) end
        )
        |> Enum.to_list()
      rescue
        e in RuntimeError -> {:raised, e.message}
      end

    {r, two()}
  end

  # a stream without effects in the same module stays what it was
  def pure do
    [1, 2, 3] |> Stream.map(&(&1 * 2)) |> Stream.filter(&(&1 > 2)) |> Enum.to_list()
  end
end
