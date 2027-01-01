defmodule GlaPlus.TlaNames do
  @moduledoc false
  # The names in TLA+ text that a process of a scenario could have as well.

  @doc "The identifiers of two characters or more, without those of fields, strings and comments."
  def names(text) do
    text =
      text
      |> String.replace(~r/\(\*.*?\*\)/s, " ")
      |> String.replace(~r/\\\*.*/, " ")
      |> String.replace(~r/"(?:[^"\\]|\\.)*"/, " ")
      # A TLA+ operator such as \div cannot define a name. Keep a bare
      # div, including one immediately after the conjunction /\.
      |> String.replace(~r/(?<!\/)\\(?:cap|cup|div|notin|subseteq)\b/, " ")
      |> String.replace(~r/\.[a-z]\w*/, " ")
      |> String.replace(~r/\b[a-z]\w*\s*\|->/, " ")

    Regex.scan(~r/\b[a-z][a-zA-Z0-9]+\b/, text) |> List.flatten() |> Enum.uniq()
  end

  @doc "Those of them that a scenario does not refuse."
  def free(text), do: Enum.reject(names(text), &refused?/1)

  @doc "Whether a process cannot have the name because the model's TLA+ has it."
  def refused?(name) do
    GlaPlus.Scenario.new(%{name: "names", clients: [{String.to_atom(name), {:m, :f, []}}]})
    false
  rescue
    e in ArgumentError -> Exception.message(e) =~ "is a name the model's own TLA+ uses"
  end

  @doc """
  The strings of an Elixir source that look like TLA+, each with its line.
  What is interpolated is `GLA` in them. Documentation and regular expressions
  are left out.
  """
  def written(source) do
    ast = Code.string_to_quoted!(source, literal_encoder: &{:ok, {:__block__, &2, [&1]}})
    {_, strings} = Macro.prewalk(ast, [], &string/2)

    strings
    |> Enum.reverse()
    |> Enum.filter(fn {_, text} ->
      text =~ ~r/\\(?:in|E|A)\b|\b(?:LET|LAMBDA|CHOOSE|DOMAIN)\b|\|->|\/\\|\\\/|^\s*Gla\w+.* == /m
    end)
  end

  defp string({:@, _, [{doc, _, _}]}, acc) when doc in [:doc, :moduledoc, :typedoc, :shortdoc],
    do: {nil, acc}

  defp string({sigil, _, _}, acc) when sigil in [:sigil_r, :sigil_R], do: {nil, acc}

  defp string({:<<>>, meta, parts} = node, acc) do
    case Enum.split_with(parts, &is_binary/1) do
      {[], _} ->
        {node, acc}

      {_, interpolated} ->
        text = Enum.map_join(parts, &if(is_binary(&1), do: &1, else: "GLA"))
        {{:__block__, meta, interpolated}, [{meta[:line], text} | acc]}
    end
  end

  defp string({:__block__, meta, [text]}, acc) when is_binary(text),
    do: {nil, [{meta[:line], text} | acc]}

  defp string(node, acc), do: {node, acc}
end
