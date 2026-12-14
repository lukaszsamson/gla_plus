defmodule GlaPlus.Step115ReviewTest do
  @moduledoc """
  What a review found in the kernel (docs/STEP41.md, "Step 115"):

    * `:erlang.unique_integer/1` without `:positive` gave `MinInt + n`,
      which is positive after `-MinInt` calls: a program that asks
      whether the integer is negative got another answer than on the
      BEAM, in a check that passed. Now the run stops at the bound of
      integers, and so does one with `:positive` above `MaxInt`.
    * a process that ended with the reason `:"$nodedown"` or `:"$unborn"`
      of its own was taken for one that ended with its node, or was not
      started: no crash. Now the kernel marks its own.

  (The third, a receive with `after 0` that gave up before all other
  steps, is in test/step110_node_steps_test.exs, "linked".)
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @fixture "test/fixtures/review_115.ex"

  defp run(name, fun, args \\ [], opts \\ []) do
    Check.run(
      Map.merge(
        %{
          name: "review_115_" <> name,
          files: [@fixture],
          clients: [alice: {Fix.Review115, fun, args}]
        },
        Map.new(opts)
      )
    )
  end

  test "the BEAM: nine integers without :positive, none is positive" do
    Code.ensure_loaded?(Fix.Review115) || Code.compile_file(@fixture)
    assert Fix.Review115.ninth() == false
    assert Fix.Review115.second() == true
  end

  test "unique_integer without :positive: the run stops where the integer would not be negative" do
    # default bounds, MinInt = -8: eight are negative, the ninth is not
    r = run("ninth", :ninth, [], checks: [:one_outcome])
    assert r.kind == :inconclusive, Check.format(r)
    assert r.reason =~ "integer bound exceeded"

    r = run("second_small", :second, [], bounds: %{min_int: -2}, checks: [:one_outcome])
    assert r.kind == :inconclusive, Check.format(r)

    # within the bound: as on the BEAM
    r = run("second", :second, [], checks: [:one_outcome])
    assert r.kind == :pass, Check.format(r)
    assert r.terminals == [%{alice: {:ok, true}}]
  end

  test "unique_integer with :positive: the run stops above MaxInt" do
    assert run("pos_in", :many_positive, [3], bounds: %{max_int: 3}).kind == :pass
    r = run("pos_over", :many_positive, [4], bounds: %{max_int: 3})
    assert r.kind == :inconclusive, Check.format(r)
    assert r.reason =~ "integer bound exceeded"
  end

  test "a process that ends with the model's reason for a stopped node has crashed" do
    for fun <- [:ends_as_downed, :ends_as_unborn, :ends_badly] do
      r = run(Atom.to_string(fun), fun)
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "NoCrash"
    end
  end
end
