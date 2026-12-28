defmodule GlaPlus.Step20TryTest do
  @moduledoc """
  try / catch / rescue / after around code without effects. The model's
  result must be what the BEAM returns.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, Fix.Try}

  setup_all do
    Loader.compile_file("test/fixtures/try.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "try",
    files: ["test/fixtures/try.ex"],
    bounds: %{max_mailbox: 2, min_int: 0, max_int: 50},
    allow_crash: true
  }

  defp run(fun, args \\ []) do
    Check.run(
      Map.merge(@scenario, %{
        name: "try_#{fun}",
        clients: [c1: {Fix.Try, fun, args}],
        props: "scenarios/results_props.tla",
        observe: true
      })
    )
  end

  funs = [
    :rescue_badarg,
    :rescue_raise,
    :catch_throw,
    :catch_exit,
    :no_error,
    :ets_then_raise,
    :after_reraises,
    :lookup_gone,
    :in_closure
  ]

  for {fun, group} <- ModelBatch.calls(funs, [:lookup_gone]) do
    if fun not in [:lookup_gone], do: @tag(:full)

    test "#{fun} returns what the BEAM returns", %{batches: batches} do
      {r, results} =
        ModelBatch.run(batches, @scenario, Fix.Try, unquote(Macro.escape(group)), unquote(fun))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [apply(Fix.Try, unquote(fun), [])]
    end
  end

  for {fun, reason} <- [
        rescue_other: "RuntimeError",
        uncaught_throw: "nocatch",
        reraise_in_rescue: "first"
      ] do
    if fun not in [:uncaught_throw], do: @tag(:full)

    test "#{fun}: an error nobody handles ends the process" do
      r = run(unquote(fun))
      assert r.kind in [:pass, :inconclusive], Check.format(r)
      assert [obs] = r.terminals
      assert ["exit", why] = Value.get(obs, {:mv, "c1"})
      assert inspect(why) =~ unquote(reason)
    end
  end

  # unsupported until step 16; see step26_try_effects_test.exs
  test "a try around a send" do
    r = run(:with_effect, [{:pid, :c1}])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert [obs] = r.terminals
    assert ["ok", v] = Value.get(obs, {:mv, "c1"})
    assert Value.to_elixir(v) == :hello
  end
end
