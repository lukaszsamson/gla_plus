# Observers with which Laws.bounded_concurrency/2 and Laws.waiters_released/2
# have nothing to check, for Fix.Exclusive (test/vacuous_capacity_test.exs).
defmodule Fix.VacuousCapacity do
  def nobody(_view), do: []

  # one waiter at the ends where alice has chosen to wait
  def waited(view), do: if(view.result.alice == {:ok, :wait}, do: [:a], else: [])
  def released(view), do: for(id <- waited(view), do: {id, :reply})

  def either, do: GlaPlus.Model.choose([:wait, :leave])
end
