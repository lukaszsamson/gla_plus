defmodule GlaPlus.UnicodeLiteralsTest do
  use ExUnit.Case, async: false

  test "escaped spellings and wide characters are distinct even in locations" do
    for name <- ["źródło/file.ex:2", "~~u00017C", "ż", "日本", "🧪"] do
      literal = GlaPlus.Compiler.str(name)
      assert GlaPlus.TLC.Value.parse(literal) == name
    end

    assert {:error, "Lexical error at line 23"} =
             GlaPlus.TLC.Output.outcome("Lexical error at line 23\nError: Parsing failed.")
  end

  @tag :full
  @tag :tlc
  @tag :tmp_dir
  test "paths and atom keys survive TLC and atom operations use the original bytes", %{
    tmp_dir: dir
  } do
    dir = Path.join(dir, "źródło")
    File.mkdir_p!(dir)
    file = Path.join(dir, "client.ex")

    File.write!(file, """
    defmodule Fix.Wide do
      def unused, do: :"ż"
      def run(a, b), do: {a, b, a == b, Atom.to_string(a), Atom.to_string(b), :"é", :"é"}
    end
    """)

    args = [:日本, :"~u0065E5~u00672C"]

    r =
      GlaPlus.Check.run(%{
        name: "wide_names",
        files: [file],
        clients: [alice: {Fix.Wide, :run, args}],
        checks: [:one_outcome]
      })

    assert r.kind == :pass, inspect(r.reason)
    assert r.terminals == [%{alice: {:ok, apply(Fix.Wide, :run, args)}}]
  end
end
