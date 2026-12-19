defmodule Fix.RepairLaws do
  def repair(:snapshot), do: [{:key, 2}]
  def repair(:journal), do: List.delete([{:key, 1}, {:key, 2}], {:key, 1})
  def repair(:stale), do: [{:key, 1}]

  def withdrawn(_view), do: [{:key, 1}]

  def present(view) do
    {:ok, rows} = view.result.replica
    rows
  end

  def reads(view) do
    [{:key, version}] = present(view)
    [{:alice, :key, 2}, {:bob, :key, 1}, {:alice, :other, 1}, {:alice, :key, version}]
  end
end
