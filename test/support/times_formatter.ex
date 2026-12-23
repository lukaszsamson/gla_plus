defmodule GlaPlus.TimesFormatter do
  @moduledoc """
  An ExUnit formatter that records how long every test took. With
  `GLA_TIMES=PATH`, test/test_helper.exs adds it to the usual one.

  A line is appended to PATH for each test that ran:

      file,milliseconds,state,tags,"test"

  `tags` are the tags that choose a tier or a phase of a run (`full`,
  `slow`, `upstream`, `timing`), joined by `|`. The time a module spends
  outside its tests (`setup_all`) is a line with the test `(module)`.
  Several VMs, the partitions of a run, can share PATH: each line is
  one write to a file opened for appending.

  `scripts/times.exs` makes test/support/times.csv from such a file.
  """
  use GenServer

  @tags [:full, :slow, :upstream, :timing]

  @impl true
  def init(_opts), do: {:ok, %{path: System.fetch_env!("GLA_TIMES"), modules: %{}}}

  @impl true
  def handle_cast({:module_started, %{name: name}}, state),
    do: {:noreply, put_in(state.modules[name], {now(), 0})}

  def handle_cast({:test_finished, %{state: {skipped, _}}}, state)
      when skipped in [:excluded, :skipped],
      do: {:noreply, state}

  def handle_cast({:test_finished, test}, state) do
    ms = div(test.time, 1000)
    tags = for tag <- @tags, test.tags[tag], do: tag
    write(state.path, test.tags.file, ms, outcome(test.state), tags, test.name)

    modules =
      Map.update(state.modules, test.module, {now(), ms}, fn {at, sum} -> {at, sum + ms} end)

    {:noreply, %{state | modules: modules}}
  end

  def handle_cast({:module_finished, module}, state) do
    {started, modules} = Map.pop(state.modules, module.name)

    # (a module none of whose tests ran has no line)
    with {at, sum} when sum > 0 <- started do
      ms = max(now() - at - sum, 0)
      write(state.path, module.file, ms, outcome(module.state), [], "(module)")
    end

    {:noreply, %{state | modules: modules}}
  end

  def handle_cast(_event, state), do: {:noreply, state}

  defp now, do: System.monotonic_time(:millisecond)

  defp outcome(nil), do: "passed"
  defp outcome({kind, _}), do: to_string(kind)

  defp write(path, file, ms, outcome, tags, name) do
    name = name |> to_string() |> String.replace("\"", "\"\"") |> String.replace("\n", " ")
    file = Path.relative_to_cwd(file)
    line = "#{file},#{ms},#{outcome},#{Enum.join(tags, "|")},\"#{name}\"\n"
    File.write!(path, line, [:append])
  end
end
