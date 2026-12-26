# ETS tables used by more than one process.
defmodule Fix.ShEts do
  # owner creates a public table and gives it away; receiver reads and writes
  def giver(other) do
    t = :ets.new(:tok, [:public, :set])
    :ets.insert(t, {:k, 1})
    :ets.give_away(t, other, :gift)
    :gave
  end

  def taker do
    receive do
      {:"ETS-TRANSFER", t, _from, :gift} ->
        :ets.update_element(t, :k, {2, 2})
        {:ets.lookup_element(t, :k, 2), :ets.info(t, :owner) == self()}
    end
  end

  # heir: the table goes to the heir when its owner ends
  def short_lived(heir) do
    t = :ets.new(:tok, [:public, :set])
    :ets.insert(t, {:k, :mine})
    :ets.setopts(t, {:heir, heir, :inherited})
    :done
  end

  def heir do
    receive do
      {:"ETS-TRANSFER", t, _from, data} -> {data, :ets.lookup(t, :k)}
    end
  end

  # protected: another process may read, not write
  def named_owner(other) do
    :ets.new(:shared_named, [:named_table, :protected])
    :ets.insert(:shared_named, {:a, 1})
    send(other, :ready)

    receive do
      :done -> :ok
    end
  end

  def reader(owner) do
    receive do
      :ready -> :ok
    end

    r = :ets.lookup(:shared_named, :a)

    w =
      try do
        :ets.insert(:shared_named, {:b, 2})
      rescue
        ArgumentError -> :not_allowed
      end

    send(owner, :done)
    {r, w}
  end

  # two writers on one public table: lost update is possible (read then write)
  def bump_owner(other) do
    :ets.new(:cnt, [:named_table, :public])
    :ets.insert(:cnt, {:n, 0})
    send(other, :go)
    bump()

    receive do
      :bumped -> :ets.lookup_element(:cnt, :n, 2)
    end
  end

  def bump_other(owner) do
    receive do
      :go -> :ok
    end

    bump()
    send(owner, :bumped)
    :ok
  end

  def read(), do: :ets.lookup_element(:cnt, :n, 2)

  def read_twice(mod, writer) do
    :ets.new(:cnt, [:named_table, :public])
    :ets.insert(:cnt, {:n, 0})

    # The try in the first closure asks whether mod.read() has an
    # effect. The second closure asks whether it ends a step.
    initial = fn ->
      :ets.lookup(:cnt, :n)

      try do
        mod.read()
      rescue
        ArgumentError -> :missing
      end
    end

    0 = initial.()
    send(writer, :go)
    [same] = Enum.map([mod], fn m -> m.read() == m.read() end)

    receive do
      :bumped -> same
    end
  end

  defp bump do
    n = :ets.lookup_element(:cnt, :n, 2)
    :ets.insert(:cnt, {:n, n + 1})
  end
end
