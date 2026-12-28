defmodule GlaPlus.Step21LibsTest do
  @moduledoc """
  Library code translated from the library's own Core Erlang: the model's
  result must be exactly what the BEAM returns.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Fix.Libs, Fix.Strings, Fix.Misc]}

  setup_all do
    Loader.compile_file("test/fixtures/libs.ex")
    Loader.compile_file("test/fixtures/strings.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "libs",
    files: ["test/fixtures/libs.ex"],
    bounds: %{max_mailbox: 2, min_int: 0, max_int: 50}
  }
  funs = ~w(q_fifo q_empty q_more lists1 lists2 lists3 enum1 enum2 enum3 enum4 enum5 ord)a

  for {fun, group} <- ModelBatch.calls(funs, [:enum5]) do
    if fun not in [:enum5], do: @tag(:full)

    test "#{fun}", %{batches: batches} do
      {r, results} =
        ModelBatch.run(batches, @scenario, Fix.Libs, unquote(Macro.escape(group)), unquote(fun))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [apply(Fix.Libs, unquote(fun), [])]
    end
  end

  describe "strings, ranges, function references" do
    for {mod, funs} <- [
          {Fix.Strings, [:interp, :parts, :eq, :key, :rng, :raise_msg]},
          {Fix.Misc, [:refs, :timers]}
        ],
        {fun, group} <- ModelBatch.calls(funs, [:rng]) do
      if fun not in [:rng], do: @tag(:full)

      test "#{inspect(mod)}.#{fun}", %{batches: batches} do
        scenario = %{@scenario | files: ["test/fixtures/strings.ex"]}

        {r, results} =
          ModelBatch.run(
            batches,
            scenario,
            unquote(mod),
            unquote(Macro.escape(group)),
            unquote(fun)
          )

        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert results == [apply(unquote(mod), unquote(fun), [])]
      end
    end
  end

  # (unsupported until step 33: Enum.chunk_every/2 goes through
  # Enumerable.reduce/3, which is a case on what the value is now)
  test "a library function that goes through the Enumerable protocol" do
    r =
      Check.run(
        Map.merge(@scenario, %{
          name: "libs_chunks",
          clients: [c1: {Fix.Libs, :chunks, []}],
          props: "scenarios/results_props.tla",
          observe: true
        })
      )

    assert r.kind == :pass, Check.format(r)
    assert [obs] = r.terminals
    assert ["ok", v] = Value.get(obs, {:mv, "c1"})
    assert Value.to_elixir(v) == Fix.Libs.chunks()
  end
end
