defmodule GlaPlus.Profile do
  @moduledoc false

  # Check.run may translate and search again, and the stats of the
  # result describe only the last attempt. Time the actual sequence in
  # the caller, including every port it opens. Nothing goes in the result.
  def measure(fun) do
    previous = Process.put(__MODULE__, [{:setup, now()}])

    try do
      result = fun.()
      {result, intervals()}
    after
      if previous, do: Process.put(__MODULE__, previous), else: Process.delete(__MODULE__)
    end
  end

  defp intervals do
    {times, _} =
      Enum.map_reduce(Process.get(__MODULE__), now(), fn {name, start}, finish ->
        {{name, finish - start}, start}
      end)

    Enum.reverse(times)
  end

  defp now, do: System.monotonic_time(:microsecond)

  def phase(name) do
    if marks = Process.get(__MODULE__), do: Process.put(__MODULE__, [{name, now()} | marks])
    :ok
  end

  # A port can split a line, or deliver several milestones at once.
  # Use only the first occurrence of each prefix in order. Never wait
  # for a line or assume all versions and modes of TLC print it.
  @stages [
    {:parse, ["\nParsing file "]},
    {:semantic, ["\nSemantic processing of module "]},
    {:initial, ["\nStarting..."]},
    {:search, ["\nFinished computing initial states:", "\nComputed "]},
    {:report, ["\nError:", "\nModel checking completed."]}
  ]

  @phases [:launch | Keyword.keys(@stages)]

  def phases, do: @phases

  # One line per completed TLC.run/2, including direct uses outside Check.
  # Isolate its marks, then give them back to any enclosing mix gla.profile.
  def record(path, dir, config, fun) do
    previous = Process.put(__MODULE__, [])

    try do
      {status, _} = result = fun.()
      stages = for {{:tlc, ^config, stage}, us} <- intervals(), do: {stage, us}
      write(path, dir, config, status, stages)
      result
    after
      marks = Process.delete(__MODULE__)
      if previous, do: Process.put(__MODULE__, marks ++ previous)
    end
  end

  defp write(path, dir, config, status, stages) do
    # A shared search begins at initialization. If it cannot supply a
    # result, the same call may then launch a fresh JVM. Count both costs.
    mode =
      cond do
        not Keyword.has_key?(stages, :launch) -> :shared
        match?([{:launch, _} | _], stages) -> :fresh
        true -> :fallback
      end

    times = for phase <- @phases, do: Enum.sum(Keyword.get_values(stages, phase))
    partition = System.get_env("MIX_TEST_PARTITION", "-")
    fields = [partition, Path.basename(dir), config, mode, status | times]
    line = Enum.map_join(fields, "\t", &String.replace(to_string(&1), ~r/[\t\r\n]/, " "))

    # File.write sends the whole line in one append across partition VMs.
    case File.write(path, line <> "\n", [:append]) do
      :ok ->
        :ok

      {:error, reason} ->
        IO.warn("cannot append TLC phases to #{path}: #{:file.format_error(reason)}")
    end
  end

  def output(last, chunk) do
    case Process.get(__MODULE__) do
      [{{:tlc, _, :report}, _} | _] ->
        :ok

      [{{:tlc, config, stage}, _} | _] ->
        data = last <> chunk
        stages = if stage == :launch, do: @stages, else: after_stage(stage, @stages)

        Enum.reduce(stages, byte_size(last), fn {next, prefixes}, offset ->
          case :binary.match(data, prefixes) do
            {i, n} when i + n > offset ->
              phase({:tlc, config, next})
              i + n

            _ ->
              offset
          end
        end)

      _ ->
        :ok
    end
  end

  defp after_stage(stage, [{stage, _} | tail]), do: tail
  defp after_stage(stage, [_ | tail]), do: after_stage(stage, tail)
end
