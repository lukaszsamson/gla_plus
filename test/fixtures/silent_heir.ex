defmodule Fix.SilentHeir do
  def run do
    heir = self()

    {pid, ref} =
      spawn_monitor(fn ->
        try do
          a = :ets.new(:a, [{:heir, heir}])
          b = :ets.new(:b, [{:heir, heir, :gift}])
          c = :ets.new(:c, [])
          :ets.setopts(c, {:heir, heir})
          send(heir, {:tables, [a, b, c]})
        rescue
          ArgumentError -> send(heir, :badarg)
        end
      end)

    receive do
      {:DOWN, ^ref, :process, ^pid, :normal} -> :ok
    end

    receive do
      :badarg ->
        :badarg

      {:tables, tabs} ->
        owned =
          for t <- tabs, do: :ets.info(t, :owner) == self() and :ets.info(t, :heir) == self()

        {owned, gifts([])}
    end
  end

  defp gifts(acc) do
    receive do
      {:"ETS-TRANSFER", _, _, data} -> gifts([data | acc])
    after
      0 -> acc
    end
  end
end
