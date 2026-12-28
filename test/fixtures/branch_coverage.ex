defmodule Fix.BranchCoverage do
  def choose(:both) do
    case GlaPlus.Model.choose([:a, :b]) do
      :a -> :same
      :b -> :same
      :c -> :other
    end
  end

  def choose(:one), do: :same

  def guarded(x) when is_integer(x) do
    if x > 0, do: :positive, else: :other
  end

  def guarded(_), do: :other

  def mailbox(x) do
    send(self(), x)

    receive do
      n when is_integer(n) and n < 0 -> :negative
      :ok -> :ok
    after
      0 -> :timeout
    end
  end

  def worker(:start) do
    spawn(fn -> :ok end)
    :ok
  end

  def worker(:stop), do: :stop

  def double(x) when is_integer(x), do: x + x
  def double(_), do: nil

  def any(x) do
    send(self(), x)

    receive do
      message -> message
    after
      0 -> :timeout
    end
  end

  def same_line(x), do: {if(x == 1, do: :up, else: :down), if(x == 2, do: :up, else: :down)}

  def deadline(time), do: :erpc.call(node(), fn -> :ok end, {:abs, time})
end
