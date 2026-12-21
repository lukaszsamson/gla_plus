defmodule Example.Accounting do
  def request(server) do
    ids = [:a, :b, :a]
    send(server, {:request, self(), ids})
    {ids, collect([])}
  end

  defp collect(answers) do
    receive do
      {:answer, answer} -> collect([answer | answers])
      :done -> answers
    end
  end

  def serve(mode) do
    receive do
      {:request, caller, [a, b, a]} ->
        send(caller, {:answer, {a, {:ok, 1}}})
        if mode != :drop, do: send(caller, {:answer, {b, {:error, :busy}}})
        send(caller, :done)
        if mode == :late, do: send(caller, {:answer, {a, {:ok, 1}}})
        :ok
    end
  end

  def requests(view), do: elem(elem(view.result.alice, 1), 0)
  def answers(view), do: elem(elem(view.result.alice, 1), 1)
end
