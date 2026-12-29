defmodule GlaPlus.AtomTablesTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelCase}

  @moduletag :tlc
  @moduletag :tmp_dir

  @atoms [:foo, :bar, :"", :"a b", :"a\nb", :"a\"b", :"c\\d", :été, Foo.Bar, true, nil, :"$1"]

  defp check(dir, function, opts) do
    file = Path.join(dir, "client.ex")

    File.write!(file, """
    defmodule Fix.Atoms do
      def names(atoms) do
        Enum.map(atoms, fn a -> {a, Atom.to_string(a), inspect(a)} end)
      end

      def inverse(atoms) do
        Enum.map(atoms, fn a -> String.to_existing_atom(Atom.to_string(a)) end)
      end
    end
    """)

    result =
      Check.run(
        Map.merge(
          %{
            name: "atom_table_#{function}",
            files: [file],
            clients: [alice: {Fix.Atoms, function, [@atoms]}],
            keep_alive: [:alice],
            observe: {ModelCase, :results},
            bounds: %{max_int: 255, max_stack: 30}
          },
          opts
        )
      )

    assert result.kind == :pass and result.exhaustive, Check.format(result)
    [%{alice: {:ok, actual}}] = result.terminals
    {actual, File.read!(Path.join(result.dir, "GlaCode.tla"))}
  end

  test "the compact table keeps literal UTF-8 bytes and inspect spellings", %{tmp_dir: dir} do
    {actual, code} = check(dir, :names, %{})
    assert actual == Enum.map(@atoms, fn a -> {a, Atom.to_string(a), inspect(a)} end)
    refute code =~ "GlaAtomsByBytes =="
  end

  @tag :full
  test "converting names to atoms keeps the reverse index", %{tmp_dir: dir} do
    {actual, code} = check(dir, :inverse, %{})
    assert actual == @atoms
    assert code =~ "GlaAtomsByBytes =="
  end

  @tag :full
  test "a custom property still has the full tables", %{tmp_dir: dir} do
    props = Path.join(dir, "AtomTables.tla")

    File.write!(props, """
    ---------------- MODULE AtomTables ----------------
    EXTENDS GlaKernel
    RoundTrip == GlaAtomsByBytes[GlaAtoms["foo"][2]] = "foo"
    ===================================================
    """)

    {actual, _} = check(dir, :names, %{props: props, invariants: ["RoundTrip"]})
    assert actual == Enum.map(@atoms, fn a -> {a, Atom.to_string(a), inspect(a)} end)
  end
end
