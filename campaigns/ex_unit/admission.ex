defmodule Campaign.Admission do
  def run(slots) do
    {:ok, _} = ExUnit.Server.start_link([])

    for mod <- [JobA, JobB, JobC, JobD] do
      ExUnit.Server.add_module(mod, %{async?: mod != JobD, group: nil, parameterize: nil})
    end

    ExUnit.Server.modules_loaded(false)

    ExUnit.Runner.run(
      [
        formatters: [],
        max_cases: slots,
        max_failures: :infinity,
        stacktrace_depth: 4,
        repeat_until_failure: 0
      ],
      nil
    )

    collect([], [])
  end

  def job(runner, mod) do
    send(runner, {:start, mod})
    send(runner, {:stop, mod})
  end

  def collect(active, done) do
    receive do
      {:start, mod} ->
        cond do
          mod == JobD and length(done) != 3 -> :early_sync
          length(active) >= 2 -> :too_many
          true -> collect([mod | active], done)
        end

      {:stop, mod} ->
        true = mod in active
        collect(List.delete(active, mod), [mod | done])
    after
      0 -> {active, Enum.sort(done)}
    end
  end

  def expected, do: {[], [JobA, JobB, JobC, JobD]}
  def correct(view), do: view.result.c1 == {:ok, expected()}

  def run_module(config, mod, _, _, _), do: job(config.runner_pid, mod)
  def ignore(_, _, _), do: :ok
  def ignore(_, _), do: :ok
  def ignore(_), do: :ok
  def manager, do: {:ok, :manager}
  def stats(_, _, _), do: {:ok, :stats}
  def callbacks(:ex_unit, :after_suite), do: []
  def filters(_, _), do: {[], []}
  def unexpected(_, _, _, _), do: exit(:unexpected_sigquit)
end
