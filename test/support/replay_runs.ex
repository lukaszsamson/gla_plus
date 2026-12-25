defmodule GlaPlus.ReplayRuns do
  @moduledoc """
  Runs the scripts of `GlaPlus.Replay` for the tests of the replay on
  several nodes, and counts the runs.

  `GLA_REPLAY_RUNS` (1 unless set) is how often a test runs a script,
  and `GLA_REPLAY_JOBS` (1) how many of these runs go at once.
  With `GLA_REPLAY_LOG` set to a file, every run adds a line to it: what
  the script's last line says (`REPRODUCED`, `OUTCOME MATCHED`, `NOT
  REPRODUCED`, `COULD NOT REPLAY`, or `OTHER`), its exit status and the
  script. So the number of runs for each can be counted:

      cut -f1 "$GLA_REPLAY_LOG" | sort | uniq -c
  """
  import ExUnit.Assertions
  alias GlaPlus.{Check, Replay, Scenario}

  # For suites that replay a counterexample and also tamper with it.
  # The suite process owns the table. Search on first use so running an
  # individual test never pays for a different scenario.
  def start_searches(%{module: module}) do
    :ets.new(module, [:named_table, :public])
    :ok
  end

  def replay_case(module, opts) do
    scenario = Scenario.new(opts)

    result =
      case :ets.lookup(module, scenario) do
        [{_, result}] ->
          result

        [] ->
          result = Check.run(scenario)
          assert result.kind == :counterexample, Check.format(result)
          :ets.insert(module, {scenario, result})
          result
      end

    # Only the search is shared. Each test still writes and runs its
    # own scripts, including any modified sources or traces.
    dir = Path.join(result.dir, "case_#{System.unique_integer([:positive])}")
    # A different scenario with the same name can prune the old run
    # directory. The script needs only the captured result and scenario.
    File.mkdir_p!(dir)
    {%{result | dir: dir}, scenario}
  end

  def replay_script(module, opts) do
    {result, scenario} = replay_case(module, opts)
    path = Path.join(result.dir, "replay.exs")
    File.write!(path, Replay.script(result, scenario))
    Path.expand(path)
  end

  @verdicts ["REPRODUCED", "OUTCOME MATCHED", "NOT REPRODUCED", "COULD NOT REPLAY"]

  def runs, do: String.to_integer(System.get_env("GLA_REPLAY_RUNS", "1"))

  @doc "The time limit of a test (ms) for as many runs of its scripts."
  def timeout(ms), do: ms * runs()

  # The first result of `fun`, called for each run.
  defp each_run(fun) do
    jobs = String.to_integer(System.get_env("GLA_REPLAY_JOBS", "1"))

    1..runs()
    |> Task.async_stream(
      fn _ ->
        try do
          {:ok, fun.()}
        rescue
          e in ExUnit.AssertionError -> {:failed, e, __STACKTRACE__}
        end
      end,
      max_concurrency: jobs,
      timeout: :infinity
    )
    |> Enum.map(fn
      {:ok, {:ok, out}} -> out
      {:ok, {:failed, e, stacktrace}} -> reraise(e, stacktrace)
    end)
    |> hd()
  end

  @doc "Runs the script once, in `cwd`: `{output, exit status}`."
  def elixir(path, cwd \\ ".") do
    path = Path.expand(path)
    {out, status} = System.cmd("elixir", [path], stderr_to_stdout: true, cd: cwd)

    if log = System.get_env("GLA_REPLAY_LOG") do
      File.write!(log, "#{verdict(out)}\t#{status}\t#{path}\n", [:append])
    end

    {out, status}
  end

  def last(out), do: out |> String.split("\n", trim: true) |> List.last() |> to_string()

  def verdict(out) do
    line = last(out)
    Enum.find(@verdicts, "OTHER", &String.starts_with?(line, &1))
  end

  @doc "Each run ends with `REPRODUCED` and status 0. The output of the first."
  def reproduced(path) do
    each_run(fn ->
      {out, status} = elixir(path)
      assert {status, last(out)} == {0, "REPRODUCED"}, out
      out
    end)
  end

  @doc """
  Each run (in `cwd`) ends with status 1 and `NOT REPRODUCED`: every step
  was taken, and the end is another one.
  """
  def not_reproduced(path, cwd \\ ".") do
    each_run(fn ->
      {out, status} = elixir(path, cwd)
      assert {status, last(out)} == {1, "NOT REPRODUCED"}, out
      out
    end)
  end

  @doc """
  Each run (in `cwd`) ends with status 3 and a last line `COULD NOT
  REPLAY: ...` that matches `reason`.
  """
  def could_not(path, reason, cwd \\ ".") do
    each_run(fn ->
      {out, status} = elixir(path, cwd)
      assert status == 3 and last(out) =~ "COULD NOT REPLAY" and last(out) =~ reason, out
      out
    end)
  end

  @doc "A copy of the script in which `text`, which is there once, is `by`."
  def change(path, name, text, by) do
    script = File.read!(path)
    assert [_, _] = String.split(script, text), "#{inspect(text)} is not there once in #{path}"
    changed = Path.join(Path.dirname(path), name)
    File.write!(changed, String.replace(script, text, by))
    changed
  end

  @doc """
  A copy of the script with the steps `a` and `b` of the trace in each
  other's place.
  """
  def swap(path, name, a, b) do
    steps(path, name, fn blocks ->
      {i, j} = {index(blocks, a), index(blocks, b)}

      blocks
      |> List.replace_at(i, Enum.at(blocks, j))
      |> List.replace_at(j, Enum.at(blocks, i))
    end)
  end

  @doc "A copy of the script with the step `a` taken just before the step `b`."
  def move_before(path, name, a, b) do
    steps(path, name, fn blocks ->
      {block, rest} = List.pop_at(blocks, index(blocks, a))
      List.insert_at(rest, index(rest, b), block)
    end)
  end

  @doc "A copy of the script without the step `n` of the trace."
  def drop(path, name, n),
    do: steps(path, name, fn blocks -> List.delete_at(blocks, index(blocks, n)) end)

  @doc "A copy of the script in whose step `n` `text`, there once, is `by`."
  def change_step(path, name, n, text, by) do
    steps(path, name, fn blocks ->
      List.update_at(blocks, index(blocks, n), fn block ->
        assert [_, _] = String.split(block, text),
               "#{inspect(text)} is not there once in #{block}"

        String.replace(block, text, by)
      end)
    end)
  end

  # (a step of a script: a line of the trace as a comment, and a map)
  defp steps(path, name, fun) do
    [head, rest] = String.split(File.read!(path), "\nsteps = [\n", parts: 2)
    [steps, tail] = String.split(rest, "\n]\n\n# the laws", parts: 2)
    blocks = fun.(String.split(steps, ~r/,\n(?=  # \d+ \[)/))
    changed = Path.join(Path.dirname(path), name)

    File.write!(
      changed,
      head <> "\nsteps = [\n" <> Enum.join(blocks, ",\n") <> "\n]\n\n# the laws" <> tail
    )

    changed
  end

  # (a step is named by its number, or by what its line of the trace
  # says: the first such step. A number changes when the model does.)
  defp index(blocks, n) when is_integer(n) do
    i = Enum.find_index(blocks, &String.starts_with?(&1, "  # #{n} ["))
    assert i, "the script has no step #{n}"
    i
  end

  defp index(blocks, %Regex{} = line), do: index(blocks, {line, 1})

  defp index(blocks, {%Regex{} = line, k}) do
    found =
      for {block, i} <- Enum.with_index(blocks), hd(String.split(block, "\n")) =~ line, do: i

    i = Enum.at(found, k - 1)
    assert i, "the script has no step #{inspect(line)} (#{k})"
    i
  end

  @doc """
  A directory to run a script in, with the scenario's `file` changed:
  `text`, which is there, is `by` (a change that leaves every line where
  it is). The script reads the files of the scenario from the directory
  it is run in.
  """
  def changed_program(path, file, text, by) do
    dir = Path.join(Path.dirname(path), "changed_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, Path.dirname(file)))
    program = File.read!(file)
    assert program =~ text
    File.write!(Path.join(dir, file), String.replace(program, text, by))
    dir
  end
end
