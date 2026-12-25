# One case per VM to avoid definitions left by an earlier compile.
# elixir campaigns/parallel_compiler/beam.exs later
alias Campaign.CompilerFiles
Code.require_file("files.ex", __DIR__)
[label] = System.argv()
{files, slots, law} = Keyword.fetch!(CompilerFiles.cases(), String.to_existing_atom(label))
dir = Path.join(System.tmp_dir!(), "gla_pc_#{System.pid()}_#{System.unique_integer([:positive])}")
File.mkdir!(dir)

try do
  paths =
    for file <- files do
      path = Path.join(dir, "#{file}.ex")

      source =
        for {:defmodule, name, needs} <- CompilerFiles.program(file) do
          body =
            for {mod, mode} <- needs do
              call = if mode == :hard, do: "ensure_compiled!", else: "ensure_compiled"
              "  Code.#{call}(#{inspect(mod)})\n"
            end

          ["defmodule #{inspect(name)} do\n", body, "end\n"]
        end

      File.write!(path, source)
      path
    end

  result =
    case Kernel.ParallelCompiler.compile(paths, max_concurrency: slots, return_diagnostics: true) do
      {:ok, modules, _} -> {:ok, Enum.sort(modules)}
      {:error, errors, _} -> {:error, Enum.map(errors, & &1.message)}
    end

  IO.inspect(result, label: label)
  true = apply(CompilerFiles, law, [%{result: %{c1: {:ok, result}}}])
after
  File.rm_rf!(dir)
end
