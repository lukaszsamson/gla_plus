defmodule GlaPlus.PrivateTableTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  @moduletag :tlc
  @file_ "test/fixtures/private_table.ex"

  for {fun, witness} <- [open: {:refused, [k: 1]}, close: {:undefined, true}] do
    test "observable step for a private table during #{fun}" do
      Loader.compile_file(@file_)

      expected =
        Task.async(fn -> apply(Fix.PrivateTable, unquote(fun), [true]) end) |> Task.await()

      assert expected == unquote(Macro.escape(witness))

      result =
        Check.run(%{
          name: "private_#{unquote(fun)}",
          files: [@file_],
          clients: [alice: {Fix.PrivateTable, unquote(fun), [false]}],
          checks: [:one_outcome],
          shared_ets: true,
          bounds: %{max_spawns: 1}
        })

      assert is_list(result.terminals), Check.format(result)
      assert %{alice: {:ok, expected}} in result.terminals
    end
  end
end
