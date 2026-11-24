defmodule Mix.Tasks.Gla.Core do
  @shortdoc "Prints the Core Erlang of the modules in a source file"
  @moduledoc """
      mix gla.core test/fixtures/counter.ex

  Prints the Core Erlang that GLA+ would compile, and the node types in it.
  """
  use Mix.Task

  @impl true
  def run([path]) do
    for {mod, _} <- GlaPlus.Loader.compile_file(path) do
      {:ok, core} = GlaPlus.Loader.core(mod)
      IO.puts("%% ===== #{inspect(mod)} =====")
      IO.puts(GlaPlus.Loader.core_text(mod))
      IO.puts("%% node types: " <> (core |> node_types() |> Enum.sort() |> Enum.join(" ")))
    end
  end

  defp node_types(core) do
    :cerl_trees.fold(fn node, acc -> MapSet.put(acc, :cerl.type(node)) end, MapSet.new(), core)
  end
end
