defmodule Fix.EtsBatches do
  @all [{:_, [], [true]}]

  # The same rows fit a single batch or two batches of one. In either
  # case the last batch reaches the end exactly when a match is in the
  # last bucket. An opaque continuation can still be empty.
  def scan(type, key) do
    t = :ets.new(:rows, [type])
    :ets.insert(t, [{key}, {key + 1}])
    {[true, true], first} = :ets.select(t, @all, 2)
    {[true], more} = :ets.select(t, @all, 1)
    {[true], second} = :ets.select(more)
    result = {finish(first), finish(second)}
    :ets.delete(t)
    result
  end

  # Scan the union first, then each key through a guard (an unbound scan).
  def overlap(a, b) do
    t = :ets.new(:rows, [:set])
    :ets.insert(t, [{a}, {b}])
    {[true], more} = :ets.select(t, @all, 1)
    {[true], last} = :ets.select(more)
    result = {finish(last), single(t, a), single(t, b)}
    :ets.delete(t)
    result
  end

  # Deleting a row does not move its key to a different bucket.
  def reinsert(key) do
    t = :ets.new(:rows, [:set])
    :ets.insert(t, {key})
    before = single(t, key)
    :ets.delete(t, key)
    :ets.insert(t, {key})
    after_insert = single(t, key)
    :ets.delete(t)
    {before, after_insert}
  end

  def drain(keys) do
    t = :ets.new(:rows, [:set])
    for key <- keys, do: :ets.insert(t, {key})
    for key <- keys, do: single(t, key)
    {[true], :"$end_of_table"} = :ets.select(t, [{{1}, [], [true]}], 1)
    :ets.delete(t)
  end

  def owner(peer, key) do
    t = :ets.new(:rows, [:set])
    :ets.insert(t, {key})
    send(peer, {self(), t, key})
    result = single(t, key)
    receive do: (:read -> result)
  end

  def reader do
    receive do
      {owner, t, key} ->
        result = single(t, key)
        send(owner, :read)
        result
    end
  end

  defp single(t, key) do
    {[true], c} = :ets.select(t, [{{:"$1"}, [{:"=:=", :"$1", key}], [true]}], 1)
    finish(c)
  end

  defp finish(c) do
    :"$end_of_table" = :ets.select(c)
    c == :"$end_of_table"
  end
end
