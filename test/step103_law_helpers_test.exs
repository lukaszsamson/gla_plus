defmodule GlaPlus.Step103LawHelpersTest do
  @moduledoc """
  A law (`finally:`, `invariants:`, `observe:`) is an Elixir function of
  the view, and its value is read from the operator it is compiled to:
  no kernel takes a step for it. A helper that the compiler writes as
  process code called through a return frame (a function with steps that
  is not small; a loop with steps called from a place that is not a last
  call, step 95; a function of a library given a closure with steps) has
  to give the law its value all the same.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag timeout: 600_000

  defp run(name, opts) do
    Check.run(
      Map.merge(
        %{
          name: "law_helpers_" <> name,
          files: ["test/fixtures/law_helpers.ex"],
          clients: [alice: {Fix.LawHelpers, :run, [3]}],
          bounds: %{max_int: 1000}
        },
        Map.new(opts)
      )
    )
  end

  for law <- [:counted, :summed, :described, :mapped, :reduced] do
    if law not in [:counted], do: @tag(:full)

    test "finally: #{law}" do
      r = run("finally_#{unquote(law)}", finally: [{Fix.LawHelpers, unquote(law)}])
      assert r.kind == :pass, Check.format(r)
    end
  end

  test "invariants:" do
    r = run("always", invariants: [{Fix.LawHelpers, :always}])
    assert r.kind == :pass, Check.format(r)
  end

  @tag :full
  test "observe:" do
    r = run("observe", observe: {Fix.LawHelpers, :outcome})
    assert r.kind == :pass, Check.format(r)

    assert r.terminals == [
             {3, 6, {:three, {:positive, 1}, {:positive, 3}, 3, 6, 3}, [2, 4, 6], 6}
           ]
  end

  test "a law that is false is found" do
    r =
      run("false",
        clients: [alice: {Fix.LawHelpers, :run, [2]}],
        finally: [{Fix.LawHelpers, :counted}]
      )

    assert {r.kind, r.property} == {:counterexample, "Fix.LawHelpers.counted/1"}, Check.format(r)
  end

  # (before, the helper's value was read as the law's, and the first of these
  # was a counterexample)
  @tag :full
  test "a helper that returns true or false is not the law" do
    r = run("no_four", finally: [{Fix.LawHelpers, :no_four}])
    assert r.kind == :pass, Check.format(r)
    r = run("no_three", finally: [{Fix.LawHelpers, :no_three}])
    assert {r.kind, r.property} == {:counterexample, "Fix.LawHelpers.no_three/1"}, Check.format(r)
  end

  @tag :full
  test "more calls inside each other than max_stack: the check says so" do
    r =
      run("deep",
        clients: [alice: {Fix.LawHelpers, :run, [20]}],
        finally: [{Fix.LawHelpers, :summed}]
      )

    assert r.kind == :unsupported and r.reason =~ "deeper than the bound max_stack",
           Check.format(r)
  end

  test "a law that sends is no function of the view" do
    r = run("tells", finally: [{Fix.LawHelpers, :tells}])
    assert r.kind == :unsupported, Check.format(r)
  end
end
