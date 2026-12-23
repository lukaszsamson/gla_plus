defmodule GlaPlus.Step21LibsTest do
  @moduledoc """
  Library code translated from the library's own Core Erlang: the model's
  result must be exactly what the BEAM returns.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Fix.Libs, Fix.Strings, Fix.Misc]}

  setup_all do
    Loader.compile_file("test/fixtures/libs.ex")
    Loader.compile_file("test/fixtures/strings.ex")
    :ok
  end

  defp run(fun) do
    Check.run(%{
      name: "libs_#{fun}",
      files: ["test/fixtures/libs.ex"],
      clients: [c1: {Fix.Libs, fun, []}],
      bounds: %{max_mailbox: 2, min_int: 0, max_int: 50},
      props: "scenarios/results_props.tla",
      observe: true
    })
  end

  for fun <- ~w(q_fifo q_empty q_more lists1 lists2 lists3 enum1 enum2 enum3 enum4 enum5 ord)a do
    if fun not in [:enum5], do: @tag(:full)

    test "#{fun}" do
      r = run(unquote(fun))
      assert r.kind == :pass, Check.format(r)
      assert [obs] = r.terminals
      assert ["ok", v] = Value.get(obs, {:mv, "c1"})
      assert Value.to_elixir(v) == apply(Fix.Libs, unquote(fun), [])
    end
  end

  describe "strings, ranges, function references" do
    for {mod, fun} <- [
          {Fix.Strings, :interp},
          {Fix.Strings, :parts},
          {Fix.Strings, :eq},
          {Fix.Strings, :key},
          {Fix.Strings, :rng},
          {Fix.Strings, :raise_msg},
          {Fix.Misc, :refs},
          {Fix.Misc, :timers}
        ] do
      if fun not in [:rng], do: @tag(:full)

      test "#{inspect(mod)}.#{fun}" do
        r =
          Check.run(%{
            name: "libs_#{unquote(fun)}",
            files: ["test/fixtures/strings.ex"],
            clients: [c1: {unquote(mod), unquote(fun), []}],
            bounds: %{max_mailbox: 2, min_int: 0, max_int: 50},
            props: "scenarios/results_props.tla",
            observe: true
          })

        assert r.kind == :pass, Check.format(r)
        assert [obs] = r.terminals
        assert ["ok", v] = Value.get(obs, {:mv, "c1"})
        assert Value.to_elixir(v) == apply(unquote(mod), unquote(fun), [])
      end
    end
  end

  # (unsupported until step 33: Enum.chunk_every/2 goes through
  # Enumerable.reduce/3, which is a case on what the value is now)
  test "a library function that goes through the Enumerable protocol" do
    r = run(:chunks)
    assert r.kind == :pass, Check.format(r)
    assert [obs] = r.terminals
    assert ["ok", v] = Value.get(obs, {:mv, "c1"})
    assert Value.to_elixir(v) == Fix.Libs.chunks()
  end
end
