Code.require_file("fixtures/pg_readers.ex", __DIR__)

defmodule GlaPlus.PgReaderStubsTest do
  use ExUnit.Case, async: false
  alias Fix.PgReaderStub
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag :full

  defp model(fun, args, stubs) do
    Check.run(%{
      name: "pg_reader_stub_#{fun}#{List.first(args)}",
      files: ["test/fixtures/pg_readers.ex"],
      clients: [alice: {PgReaderStub, fun, args}],
      observe: {PgReaderStub, :result},
      keep_alive: [:alice],
      stubs: stubs
    })
  end

  test "a replacement inside a library call can see which member comes first" do
    assert {false, false} = PgReaderStub.read(:beam)
    r = model(:read, [:set], %{{Enum, :to_list, 1} => {PgReaderStub, :first}})
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [{:ok, false}]

    if function_exported?(Enum, :__in__, 2) do
      r = model(:read, [:in], %{{:lists, :member, 2} => {PgReaderStub, :is_first}})
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [{:ok, false}]
    end
  end

  test "the internal read adds no public function to :pg" do
    assert_raise UndefinedFunctionError, &PgReaderStub.unavailable/0
    r = model(:unavailable, [], %{})
    assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
    assert Check.format(r) =~ ":undef"
  end
end
