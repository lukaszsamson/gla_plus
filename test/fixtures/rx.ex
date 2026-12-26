# Regular expressions.
defmodule Fix.Rx do
  def match(s), do: Regex.match?(~r/^a+b$/i, s)
  def op(s), do: {s =~ ~r/\d+/, s =~ "b1", s =~ ""}
  def run(s), do: Regex.run(~r/(\w+)@(\w+)\.com/, s)
  def backtrack(s), do: Regex.run(~r/^([a-z]+)([a-z]*)abc$/i, s)
  def skipped(s), do: Regex.run(~r/(|(?=b)){0}/, s)
  def self_reference(s), do: Regex.run(~r/(a?|\1)a\1/, s)
  def run_index(s), do: Regex.run(~r/b+/, s, return: :index)
  def run_rest(s), do: Regex.run(~r/(a)(b)?(c)?/, s, capture: :all_but_first)
  def named(s), do: Regex.named_captures(~r/(?<key>\w+)=(?<value>\d*)/, s)
  def scan(s), do: Regex.scan(~r/(\d)(\w)?/, s)
  def scan_empty(s), do: Regex.scan(~r/a*/, s)
  def replace(s), do: Regex.replace(~r/(\w+)=(\d+)/, s, "\\2:\\1")
  def replace_fun(s), do: Regex.replace(~r/\d/, s, fn d -> "<" <> d <> ">" end)
  def replace_once(s), do: Regex.replace(~r/a/, s, "_", global: false)
  def split(s), do: Regex.split(~r/\s*,\s*/, s)
  def split_opts(s), do: Regex.split(~r/-/, s, parts: 2, trim: true)
  def split_captures(s), do: Regex.split(~r/[,;]/, s, include_captures: true)
  def string_match(s), do: String.match?(s, ~r/^[a-z]+$/)
  def string_replace(s), do: {String.replace(s, ~r/[aeiou]/, "*"), String.replace(s, "a", "A")}

  def string_split(s),
    do: {String.split(s, ~r/\d/), String.split(s, "1"), String.split(s, ~r/\d/, parts: 2)}

  def compiled(s), do: Regex.match?(Regex.compile!("^" <> s <> "+$"), "aaa")
  def compile_opts(s), do: Regex.run(Regex.compile!("A(.)", "is"), s)
  def source, do: {Regex.source(~r/a.c/), Regex.opts(~r/a.c/m), Regex.names(~r/(?<b>.)(?<a>.)/)}
  def escape(s), do: Regex.match?(Regex.compile!(Regex.escape(s)), "a.b")

  def compile_branch(s) do
    case Regex.compile(s) do
      {:ok, _} -> :accepted
      {:error, _} -> :rejected
    end
  end

  def lookbehind(s), do: Regex.match?(~r/(?<=a)b/, s)
  def non_ascii(s), do: Regex.match?(~r/é+/u, s)
end
