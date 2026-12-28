defmodule GlaPlus.Step51FloatsTest do
  @moduledoc """
  Floats as exact fractions: `/`, `+ - *` with a float, `trunc`, `round`,
  `floor`, `ceil`, `float`, comparison, `==` against `===`, floats in
  terms. The cases are ones a double has exactly or that rounding does
  not touch; where rounding decides, the model differs from the BEAM and
  says so in its assumptions. Results are compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}
  alias Fix.Floats, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/floats.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "floats",
    files: ["test/fixtures/floats.ex"],
    keep_alive: [:c1],
    floats: :fractions,
    clock: :quiet,
    timer_budgets: %{idle: 0},
    bounds: %{max_mailbox: 4, min_int: -100, max_int: 5000, max_spawns: 5}
  }

  defp run(fun, exits), do: ModelBatch.single(@scenario, D, fun, exits)

  # what the function ends with on the BEAM, in a process of its own
  defp beam(fun) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(D, fun, [])}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
      {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
    end
  end

  cases = [:arith, :interval, :compare, :in_terms, :not_a_number, :by_zero]

  for {fun, group} <- ModelBatch.functions(cases, :not_a_number) do
    if fun != :not_a_number, do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(unquote(fun))

      {r, results} =
        ModelBatch.function(batches, @scenario, D, unquote(fun), unquote(Macro.escape(group)))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  @tag :full
  test "a result with floats says what floats are here" do
    {r, _} = run(:interval, [])
    assert Enum.any?(r.assumptions, &(&1 =~ "floats are exact fractions"))
  end

  # (review round 7: 0.1 + 0.2 is 0.3 in fractions and is not in doubles;
  # a program that tells the two apart must not get a pass by default)
  test "without the option a float stops the check" do
    Loader.compile_file("test/fixtures/review7.ex")

    scenario = %{
      name: "floats_default",
      files: ["test/fixtures/review7.ex"],
      clients: [c1: {Fix.R7, :float_exit, []}],
      bounds: %{max_mailbox: 4, min_int: 0, max_int: 50}
    }

    r = Check.run(scenario)
    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "floats: :fractions"

    # asked for: a pass, for the other arithmetic, and it says so
    r = Check.run(Map.put(scenario, :floats, :fractions))
    assert r.kind == :pass
    assert Check.format(r) =~ "with floats as exact fractions"
  end
end
