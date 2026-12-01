defmodule GlaPlus.TLC.Value do
  @moduledoc """
  Parses values as TLC prints them, and renders encoded BEAM terms
  (see `priv/tla/GlaTerm.tla`) in Elixir syntax.

  Parsed form: integers, booleans, strings as binaries, `{:mv, name}` for
  model values, lists for sequences, `{:set, list}`, `{:rec, map}` and
  `{:fun, [{key, value}]}`.
  """

  def parse(text) do
    {value, _rest} = text |> tokens() |> value()
    value
  end

  @token ~r/\s*(\|->|:>|@@|<<|>>|\[|\]|\{|\}|\(|\)|,|"(?:[^"\\]|\\.)*"|-?\d+|[A-Za-z_][A-Za-z0-9_]*)/

  defp tokens(text), do: Regex.scan(@token, text, capture: :all_but_first) |> List.flatten()

  defp value(["<<" | rest]), do: items(rest, ">>", [])

  defp value(["{" | rest]) do
    {items, rest} = items(rest, "}", [])
    {{:set, items}, rest}
  end

  defp value(["[" | rest]), do: fields(rest, %{})
  defp value(["(" | rest]), do: mappings(rest, [])
  defp value(["TRUE" | rest]), do: {true, rest}
  defp value(["FALSE" | rest]), do: {false, rest}

  defp value([<<?", _::binary>> = s | rest]),
    do: {s |> String.slice(1..-2//1) |> unescape(), rest}

  defp value([tok | rest]) do
    case Integer.parse(tok) do
      {n, ""} -> {n, rest}
      _ -> {{:mv, tok}, rest}
    end
  end

  # TLC writes a string as TLA+ reads it: \" \\ \n \t \r \f
  defp unescape(s), do: unescape(s, "")
  defp unescape("\\n" <> rest, acc), do: unescape(rest, acc <> "\n")
  defp unescape("\\t" <> rest, acc), do: unescape(rest, acc <> "\t")
  defp unescape("\\r" <> rest, acc), do: unescape(rest, acc <> "\r")
  defp unescape("\\f" <> rest, acc), do: unescape(rest, acc <> "\f")
  defp unescape("\\" <> <<c::utf8, rest::binary>>, acc), do: unescape(rest, acc <> <<c::utf8>>)
  defp unescape(<<c::utf8, rest::binary>>, acc), do: unescape(rest, acc <> <<c::utf8>>)
  defp unescape("", acc), do: acc

  defp items([close | rest], close, acc), do: {Enum.reverse(acc), rest}
  defp items(["," | rest], close, acc), do: items(rest, close, acc)

  defp items(toks, close, acc) do
    {v, rest} = value(toks)
    items(rest, close, [v | acc])
  end

  defp fields(["]" | rest], acc), do: {{:rec, acc}, rest}
  defp fields(["," | rest], acc), do: fields(rest, acc)

  defp fields([name, "|->" | rest], acc) do
    {v, rest} = value(rest)
    fields(rest, Map.put(acc, name, v))
  end

  defp mappings([")" | rest], acc), do: {{:fun, Enum.reverse(acc)}, rest}
  defp mappings(["@@" | rest], acc), do: mappings(rest, acc)

  defp mappings(toks, acc) do
    {k, [":>" | rest]} = value(toks)
    {v, rest} = value(rest)
    mappings(rest, [{k, v} | acc])
  end

  @doc "Looks up a key in a parsed function or record."
  def get({:fun, pairs}, key), do: Enum.find_value(pairs, fn {k, v} -> k == key && v end)
  def get({:rec, map}, key), do: Map.get(map, key)
  def get(_, _), do: nil

  @doc "Renders an encoded term in Elixir syntax."
  def term({:rec, %{"i" => n}}), do: Integer.to_string(n)
  def term({:rec, %{"a" => a}}) when a in ["true", "false", "nil"], do: a
  def term({:rec, %{"a" => a}}), do: inspect(String.to_atom(a))
  def term({:rec, %{"t" => es}}), do: "{" <> Enum.map_join(es, ", ", &term/1) <> "}"
  def term({:rec, %{"l" => es}}), do: "[" <> Enum.map_join(es, ", ", &term/1) <> "]"

  def term({:rec, %{"il" => es, "it" => t}}),
    do: "[" <> Enum.map_join(es, ", ", &term/1) <> " | " <> term(t) <> "]"

  def term({:rec, %{"fn" => n, "fd" => d}}), do: Float.to_string(n / d)
  def term({:rec, %{"p" => p}}), do: "#PID<" <> pid(p) <> ">"
  def term({:rec, %{"r" => [p, n]}}), do: "#Ref<#{pid(p)}.#{n}>"
  def term({:rec, %{"e" => [p, n]}}), do: "#ETS<#{pid(p)}.#{n}>"
  def term({:rec, %{"b" => s}}), do: inspect(text(s), binaries: :as_strings)

  def term({:rec, %{"m" => f}}) do
    pairs =
      case f do
        {:fun, pairs} -> pairs
        list when is_list(list) -> list |> Enum.with_index(1) |> Enum.map(fn {v, i} -> {i, v} end)
      end

    "%{" <> Enum.map_join(pairs, ", ", fn {k, v} -> "#{term(k)} => #{term(v)}" end) <> "}"
  end

  def term(other), do: plain(other)

  @doc """
  Converts an encoded term back to an Elixir term. A pid is `{:pid,
  name}`, a reference `{:ref, name, n}`, a function `:function`.
  """
  def to_elixir({:rec, %{"i" => n}}), do: n
  def to_elixir({:rec, %{"a" => a}}), do: String.to_atom(a)
  def to_elixir({:rec, %{"t" => es}}), do: es |> Enum.map(&to_elixir/1) |> List.to_tuple()
  def to_elixir({:rec, %{"l" => es}}), do: Enum.map(es, &to_elixir/1)

  def to_elixir({:rec, %{"il" => es, "it" => t}}),
    do: es |> Enum.map(&to_elixir/1) |> Enum.reverse() |> Enum.reduce(to_elixir(t), &[&1 | &2])

  def to_elixir({:rec, %{"fn" => n, "fd" => d}}), do: n / d
  def to_elixir({:rec, %{"b" => s}}), do: text(s)

  def to_elixir({:rec, %{"m" => {:fun, pairs}}}),
    do: Map.new(pairs, fn {k, v} -> {to_elixir(k), to_elixir(v)} end)

  def to_elixir({:rec, %{"m" => []}}), do: %{}

  # What has no Elixir term outside the run: a pid, a reference and a
  # function come back as tagged tuples naming the model's process.
  def to_elixir({:rec, %{"p" => p}}), do: {:pid, pid(p)}
  def to_elixir({:rec, %{"r" => [p, n]}}), do: {:ref, pid(p), n}
  def to_elixir({:rec, %{"e" => [p, n]}}), do: {:ets, pid(p), n}
  def to_elixir({:rec, %{"f" => _}}), do: :function

  def pid({:mv, name}), do: name
  def pid(other), do: plain(other)

  @doc "Renders any parsed value compactly, for diagnostics."
  def plain({:mv, name}), do: name
  def plain(list) when is_list(list), do: "<<" <> Enum.map_join(list, ", ", &plain/1) <> ">>"
  def plain({:set, items}), do: "{" <> Enum.map_join(items, ", ", &plain/1) <> "}"

  def plain({:rec, map} = rec) do
    if map_size(map) == 1 and hd(Map.keys(map)) in ~w(i a t l m p r e b) do
      term(rec)
    else
      "[" <> Enum.map_join(map, ", ", fn {k, v} -> "#{k} |-> #{plain(v)}" end) <> "]"
    end
  end

  def plain({:fun, pairs}),
    do: "(" <> Enum.map_join(pairs, " @@ ", fn {k, v} -> "#{plain(k)} :> #{plain(v)}" end) <> ")"

  def plain(s) when is_binary(s), do: inspect(s)
  def plain(other), do: to_string(other)

  # a binary value: a sequence of bytes
  defp text(bytes) when is_list(bytes), do: :erlang.list_to_binary(bytes)
end
