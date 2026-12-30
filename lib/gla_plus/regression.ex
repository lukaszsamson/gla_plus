defmodule GlaPlus.Regression do
  @moduledoc false

  # Keep the scenario as the source of the workload, properties and
  # bounds. In particular, do not copy the losing schedule into a test
  # that would pass if some other schedule still violated the law.
  def write!(file, path, %{kind: :counterexample} = result) do
    relative = Path.relative_to(Path.expand(path), Path.dirname(Path.expand(file)), force: true)

    name =
      Path.basename(file, "_test.exs")
      |> String.replace(~r/[^a-zA-Z0-9]+/, "_")
      |> String.slice(0, 200)

    # Identically named files in different directories may compile together.
    suffix = :crypto.hash(:sha256, Path.expand(file)) |> Base.encode16() |> binary_part(0, 12)
    title = String.slice("regression for #{result.property || "counterexample"}", 0, 200)

    source = """
    defmodule GlaPlus#{Macro.camelize(name)}Test#{suffix} do
      use ExUnit.Case, async: false

      # Translation and each TLC search have their own time limits.
      @tag timeout: :infinity
      test #{literal(title)} do
        path = Path.join(__DIR__, #{literal(relative)})
        scenario = GlaPlus.Scenario.load(path)
        GlaPlus.Laws.check!([%{scenario | search: :exhaustive}])
      end
    end
    """

    formatted = Code.format_string!(source)
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, [formatted, "\n"], [:exclusive])
  end

  defp literal(string), do: inspect(string, binaries: :as_strings, printable_limit: :infinity)
end
