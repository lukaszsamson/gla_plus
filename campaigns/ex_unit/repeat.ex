defmodule Campaign.Repeat do
  def run do
    {:ok, _} = ExUnit.Server.start_link([])

    for mod <- [JobA, JobB, JobC, JobD, JobB] do
      ExUnit.Server.add_module(mod, %{
        async?: mod != JobD,
        group: if(mod == JobB, do: :database),
        parameterize: if(mod == JobB, do: [%{n: 1}, %{n: 2}])
      })
    end

    ExUnit.Server.modules_loaded(true)
    {_, {async, sync}} = round_of_tests()
    first = collect([])
    :ok = ExUnit.Server.restore_modules(async, sync)
    round_of_tests()
    {first, collect([])}
  end

  defp round_of_tests do
    ExUnit.Runner.run(
      [
        formatters: [],
        seed: 0,
        max_cases: 1,
        max_failures: :infinity,
        stacktrace_depth: 4,
        repeat_until_failure: 1
      ],
      nil
    )
  end

  def run_module(config, mod, async?, group, params) do
    send(config.runner_pid, {:ran, {mod, async?, group, params}})
  end

  def collect(acc) do
    receive do
      {:ran, entry} -> collect([entry | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  def valid?({first, second}) do
    Enum.all?([first, second], fn round ->
      Enum.sort(round) == [
        {JobA, true, nil, %{}},
        {JobB, true, :database, %{n: 1}},
        {JobB, true, :database, %{n: 2}},
        {JobC, true, nil, %{}},
        {JobD, false, nil, %{}}
      ] and List.last(round) == {JobD, false, nil, %{}}
    end)
  end

  def correct(%{result: %{c1: {:ok, pair}}}), do: valid?(pair)
  def correct(_), do: false

  def stable(view) do
    correct(view) and match?({:ok, {same, same}}, view.result.c1)
  end
end
