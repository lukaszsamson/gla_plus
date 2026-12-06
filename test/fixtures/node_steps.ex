# Steps of one node taken together (test/step105_node_steps_test.exs).
#
# Three nodes, a process on each; every function is given the pids of
# the other two, in the order of the nodes.
defmodule Fix.NodeSteps do
  # ---- the order of two deliveries decides what is in a table.
  # a keeps a public table and takes two messages, one from b and one
  # from c; each is several uses of the table. Whichever comes last is
  # what the table says.
  def keeper(_b, _c) do
    :ets.new(:kept, [:named_table, :public])
    :ets.insert(:kept, {:count, 0})
    first = take()
    second = take()
    {first, second, :ets.lookup(:kept, :last), :ets.lookup(:kept, :count)}
  end

  defp take do
    receive do
      {:put, who} ->
        [{:count, n}] = :ets.lookup(:kept, :count)
        :ets.insert(:kept, {:last, who})
        :ets.insert(:kept, {:count, n + 1})
        who
    end
  end

  def puts_b(a, _c), do: put(a, :b)
  def puts_c(a, _b), do: put(a, :c)

  defp put(a, who) do
    # (a table of its own, used before and after the message)
    :ets.new(:mine, [:named_table, :public])
    :ets.insert(:mine, {:sent, false})
    send(a, {:put, who})
    :ets.insert(:mine, {:sent, true})
    :ets.lookup(:mine, :sent)
  end

  # ---- a reader that a message from another node wakes between two
  # writes of a process of its own node.
  # a (writer): two rows that are equal before and after; it tells b to
  # go, and writes one row and then the other. b, told, uses a table of
  # its own a few times and tells the reader, which is a second process
  # of a's node. The reader reads both rows.
  def writer(b, _c) do
    :ets.new(:rows, [:named_table, :public])
    :ets.insert(:rows, {:x, 0})
    :ets.insert(:rows, {:y, 0})
    me = self()
    reader = spawn(fn -> reader(me) end)
    send(b, {:go, reader})
    :ets.insert(:rows, {:x, 1})
    :ets.insert(:rows, {:y, 1})
    receive do: ({:read, rows} -> rows)
  end

  defp reader(writer) do
    receive do
      :look ->
        [{:x, x}] = :ets.lookup(:rows, :x)
        [{:y, y}] = :ets.lookup(:rows, :y)
        send(writer, {:read, {x, y}})
    end
  end

  def relay(_a, _c) do
    :ets.new(:mine, [:named_table, :public])

    receive do
      {:go, reader} ->
        :ets.insert(:mine, {:told, 1})
        :ets.insert(:mine, {:told, 2})
        :ets.lookup(:mine, :told)
        send(reader, :look)
        :told
    end
  end

  def idle(_a, _b), do: :idle

  # the law the reader breaks: the two rows are equal whenever they are read
  def rows_equal(view) do
    case view.result.alice do
      {:ok, {x, y}} -> x == y
      _ -> true
    end
  end

  # ---- the same with a reader that sleeps: under the quiet clock it
  # reads when nobody can take a step, and the rows are equal.
  def writer_sleeper(b, _c) do
    :ets.new(:rows, [:named_table, :public])
    :ets.insert(:rows, {:x, 0})
    :ets.insert(:rows, {:y, 0})
    me = self()

    spawn(fn ->
      Process.sleep(100)
      [{:x, x}] = :ets.lookup(:rows, :x)
      [{:y, y}] = :ets.lookup(:rows, :y)
      send(me, {:read, {x, y}})
    end)

    send(b, {:go, self()})
    :ets.insert(:rows, {:x, 1})
    :ets.insert(:rows, {:y, 1})
    receive do: (:look -> :ok)
    receive do: ({:read, rows} -> rows)
  end

  # ---- a writer that a process of another node ends between two
  # writes: it is linked to b, and b, told, exits. The table is the
  # holder's, which outlives the writer and reads it later.
  def holder(b, _c) do
    :ets.new(:rows, [:named_table, :public])
    :ets.insert(:rows, {:x, 0})
    :ets.insert(:rows, {:y, 0})

    spawn(fn ->
      Process.link(b)
      send(b, :go)
      :ets.insert(:rows, {:x, 1})
      :ets.insert(:rows, {:y, 1})
    end)

    Process.sleep(100)
    [{:x, x}] = :ets.lookup(:rows, :x)
    [{:y, y}] = :ets.lookup(:rows, :y)
    {x, y}
  end

  def ender(_a, _c) do
    receive do: (:go -> exit(:boom))
  end

  # ---- three nodes that each use a table of their own many times and
  # then tell the next: nothing of it can be told apart.
  def ring_a(b, _c), do: ring(b, true)
  def ring_b(_a, c), do: ring(c, false)
  def ring_c(a, _b), do: ring(a, false)

  defp ring(next, first) do
    :ets.new(:mine, [:named_table, :public])
    for i <- 1..6, do: :ets.insert(:mine, {i, i})
    if first, do: send(next, {:token, 1})

    receive do
      {:token, n} ->
        for i <- 1..6, do: :ets.insert(:mine, {i, n})
        unless first, do: send(next, {:token, n + 1})
        {n, :ets.tab2list(:mine) |> length()}
    end
  end
end
