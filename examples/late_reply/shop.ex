# A shop that takes 30 ms to charge an order, and a buyer that waits 50
# ms for the answer and then asks again. One buyer is always answered in
# time. Of two, the second waits for the first: its answer is late, not
# lost, and the order it asks for again is charged again.
#
# The argument says what the shop does with an order it has charged:
# :every_request charges it again, :by_id answers and does not.
defmodule Example.Shop do
  use GenServer

  def init(mode), do: {:ok, {mode, []}}

  def handle_call({:charge, id}, _from, {mode, charged}) do
    if mode == :by_id and :lists.member(id, charged) do
      {:reply, :ok, {mode, charged}}
    else
      Process.sleep(30)
      {:reply, :ok, {mode, [id | charged]}}
    end
  end
end

defmodule Example.Buyer do
  # {the order, how it was answered}
  def buy(shop, id) do
    :ok = GenServer.call(shop, {:charge, id}, 50)
    {id, :in_time}
  catch
    :exit, {:timeout, _call} ->
      :ok = GenServer.call(shop, {:charge, id}, :infinity)
      {id, :asked_again}
  end
end

defmodule Example.ShopLaws do
  # what the shop has charged, and what the buyers ordered
  def charged(view), do: elem(view.state.shop, 1)
  def ordered(view), do: for({_buyer, {:ok, {id, _}}} <- Map.to_list(view.result), do: id)

  # for cover_finally: a buyer did ask again
  def asked_again(view), do: how(view.result.alice) or how(view.result.bob)

  defp how(result), do: match?({:ok, {_id, :asked_again}}, result)
end
