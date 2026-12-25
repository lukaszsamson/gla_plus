defmodule GlaPlus.ExpectExitTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :full
  @moduletag :tlc
  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    file = Path.join(dir, "client.ex")

    File.write!(file, """
    defmodule Fix.ExpectExit do
      def run do
        IO.puts("before spawn")
        spawn(fn -> exit(:done) end)
      end

      def stop, do: exit(:done)
      def start, do: spawn(fn -> exit(:done) end)
    end
    """)

    %{scenario: %{name: "expected_exit", files: [file], expect_exit: [spawned1: :done]}}
  end

  test "an unreachable spawn does not hide an unsupported call", %{scenario: s} do
    result = Check.run(Map.put(s, :clients, alice: {Fix.ExpectExit, :run, []}))
    assert result.kind == :unsupported, Check.format(result)
    assert result.reason =~ "IO.puts/1"
  end

  test "a misspelled name is not an unreachable child", %{scenario: s} do
    scenario = Map.put(s, :clients, alice: {Fix.ExpectExit, :stop, []})

    assert_raise ArgumentError, ~r/expect_exit: :spawnd1/, fn ->
      Check.run(%{scenario | expect_exit: [spawnd1: :done]})
    end
  end

  test "declared clients and reachable children keep their expected exits", %{scenario: s} do
    for {fun, name} <- [stop: :alice, start: :spawned1] do
      scenario = Map.put(s, :clients, alice: {Fix.ExpectExit, fun, []})
      r = Check.run(%{scenario | expect_exit: [{name, :other}, {name, :done}]})
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end
end
