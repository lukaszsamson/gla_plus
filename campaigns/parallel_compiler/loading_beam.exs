# Use a fresh VM for each case. The compiler adds the output path to it.
[label] = System.argv()

files =
  Map.fetch!(
    %{
      "failed" => [:needs_a, :one_a],
      "unused" => [:one_a],
      "consumer" => [:needs_a, :one_a],
      "producer" => [:one_a, :needs_a],
      "two" => [:needs_a, :one_a, :needs_a_2]
    },
    label
  )

dir =
  Path.join(
    System.tmp_dir!(),
    "gla_loading_#{System.pid()}_#{System.unique_integer([:positive])}"
  )

File.mkdir!(dir)

try do
  false = :code.is_loaded(ModA)

  paths =
    for file <- files do
      path = Path.join(dir, "#{file}.ex")

      body =
        if file == :one_a do
          """
          defmodule ModA do
            @on_load :init
            def init, do: #{if label == "failed", do: ":oops", else: ":ok"}
            def value, do: 42
          end
          """
        else
          check =
            if label == "failed" do
              "false = :code.is_loaded(ModA)"
            else
              "{:file, _} = :code.is_loaded(ModA)\n42 = ModA.value()"
            end

          """
          ModA = Code.ensure_compiled!(ModA)
          #{check}
          """
        end

      File.write!(path, body)
      path
    end

  {:ok, [ModA], _} =
    Kernel.ParallelCompiler.compile_to_path(paths, dir,
      max_concurrency: 2,
      return_diagnostics: true
    )

  true = File.regular?(Path.join(dir, "Elixir.ModA.beam"))
  loaded = :code.is_loaded(ModA) != false
  true = loaded == label not in ["unused", "failed"]
  if label == "failed", do: {:error, :on_load_failure} = Code.ensure_compiled(ModA)
  IO.inspect(loaded, label: "#{label} loaded")
after
  File.rm_rf!(dir)
end
