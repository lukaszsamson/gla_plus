defmodule GlaPlus.Profile do
  @moduledoc false

  # Check.run may translate and search again, and the stats of the
  # result describe only the last attempt. Time the actual sequence in
  # the caller, including every port it opens. Nothing goes in the result.
  def measure(fun) do
    previous = Process.put(__MODULE__, [{:setup, now()}])

    try do
      result = fun.()
      stop = now()

      {times, _} =
        Enum.map_reduce(Process.get(__MODULE__), stop, fn {name, start}, finish ->
          {{name, finish - start}, start}
        end)

      {result, Enum.reverse(times)}
    after
      if previous, do: Process.put(__MODULE__, previous), else: Process.delete(__MODULE__)
    end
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
