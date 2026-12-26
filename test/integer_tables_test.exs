defmodule GlaPlus.IntegerTablesTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag :full

  defp check(name, fun, args) do
    Check.run(%{
      name: name,
      files: ["test/fixtures/integer_tables.ex"],
      clients: [alice: {Fix.IntegerTables, fun, args}],
      bounds: %{max_int: 65_535},
      checks: [:one_outcome]
    })
  end

  test "inlined lookups share their table but different alphabets stay separate" do
    data = :binary.copy(<<255, 254, 0, 3>>, 10)
    r = check("integer_tables", :encode, [data])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    expected = {Base.encode64(data), Base.url_encode64(data, padding: false)}
    assert r.terminals == [%{alice: {:ok, expected}}]
    code = File.read!(Path.join(r.dir, "GlaCode.tla"))
    assert length(Regex.scan(~r/^GlaIntTuple\d+ ==/m, code)) == 2
  end

  test "an out-of-range table entry stops the check only when the tuple is evaluated" do
    skipped = check("skip_table", :lookup, [false, 0])
    assert skipped.kind == :pass and skipped.exhaustive, Check.format(skipped)
    assert skipped.terminals == [%{alice: {:ok, :skipped}}]
    used = check("use_table", :lookup, [true, 0])
    assert used.kind == :inconclusive, Check.format(used)
    assert used.reason =~ "2147483648"
  end
end
