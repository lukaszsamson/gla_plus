defmodule Fix.CompareResult do
  def crash(last), do: send_more(25, last)
  defp send_more(0, last), do: exit(last)

  defp send_more(n, last) do
    send(self(), :move)
    receive do: (:move -> send_more(n - 1, last))
  end

  def choose(last), do: GlaPlus.Model.choose(Enum.to_list(1..22) ++ [last])
  def observe(view), do: view.result.alice
end
