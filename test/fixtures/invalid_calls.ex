defmodule Fix.InvalidCalls do
  # Each choice runs the same code as the real nodes. Keep the chosen
  # arguments for cover_finally, then compare the original client results.
  def run(bob, cases) do
    {op, what} = choice = GlaPlus.Model.choose(cases)
    {choice, Fix.DistributedCalls.invalid(bob, op, what)}
  end

  def rejected(view, choice), do: view.result.alice == {:ok, {choice, :badarg}}

  def results(view) do
    {:ok, {_, answer}} = view.result.alice
    %{alice: {:ok, answer}, bob: view.result.bob}
  end
end
