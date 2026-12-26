defmodule Campaign.Batch do
  def now, do: 0
  def convert(0, _, _), do: 0

  def run do
    {:ok, _} = ExUnit.Server.start_link([])
    owner = self()

    spawn(fn ->
      add(SuiteA, true, nil)
      add(SuiteB, true, :database)
      add(SuiteC, true, :database)
      add(SuiteD, false, nil)
      ExUnit.Server.modules_loaded(false)
      send(owner, :loaded)
    end)

    one = ExUnit.Server.take_async_modules(1)
    two = ExUnit.Server.take_async_modules(1)
    last = ExUnit.Server.take_async_modules(1)
    sync = ExUnit.Server.take_sync_modules()

    receive do
      :loaded -> {one, two, last, sync}
    end
  end

  defp add(mod, async?, group) do
    ExUnit.Server.add_module(mod, %{async?: async?, group: group, parameterize: nil})
  end

  def expected,
    do:
      {[{nil, [{SuiteA, %{}}]}], [{:database, [{SuiteB, %{}}, {SuiteC, %{}}]}], nil,
       [{SuiteD, %{}}]}

  def correct(view), do: view.result.c1 == {:ok, expected()}
end
