defmodule Fix.Verdicts do
  def choose, do: GlaPlus.Model.choose([:a, :b])

  def maybe_unsupported do
    if GlaPlus.Model.choose([true, false]), do: File.read("unknown"), else: :ok
  end

  def timer do
    Process.send_after(self(), :later, 1)
    :ok
  end

  def overflow do
    send(self(), :first)
    send(self(), :second)
    :ok
  end

  def yes(_), do: true
  def no(_), do: false
end
