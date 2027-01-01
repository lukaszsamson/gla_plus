defmodule GlaPlus.Step224NotExportedTest do
  @moduledoc """
  A call from outside a module finds what the module exports, in the library
  as in the scenario's own modules: anything else is the error undef.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag :capture_log
  @fixture "test/fixtures/not_exported.ex"
  @compile {:no_warn_undefined, Fix.NotExported}

  setup_all do
    GlaPlus.Loader.compile_file(@fixture)
    # (function_exported?/3 is false for a module that is not loaded yet)
    Code.ensure_all_loaded!([Enum, :lists, :pg, Registry])
    :ok
  end

  defp model(fun, args \\ []) do
    Check.run(%{
      name: "not_exported_#{fun}#{List.first(args)}",
      files: [@fixture],
      clients: [c1: {Fix.NotExported, fun, args}],
      observe: {Fix.NotExported, :result},
      keep_alive: [:c1],
      expect_exit: if(fun == :spawned, do: [spawned1: {:undef, []}], else: []),
      bounds: %{max_spawns: 2, max_stack: 60, max_int: 200}
    })
  end

  defp agrees(fun, args \\ []) do
    expected = Task.await(Task.async(Fix.NotExported, fun, args))
    r = model(fun, args)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [{:ok, expected}]
    expected
  end

  test "the list is of functions that are there and not exported" do
    private = Fix.NotExported.private()
    assert length(private) >= 20

    for {m, f, a} <- private do
      {^m, bin, _} = :code.get_object_code(m)
      {:ok, {^m, [locals: locals, exports: exports]}} = :beam_lib.chunks(bin, [:locals, :exports])
      assert {f, a} in locals and {f, a} not in exports, inspect({m, f, a})
    end
  end

  for form <- [:remote, :applied, :with_list, :captured, :computed] do
    if form != :remote, do: @tag(:full)

    test "#{form}: the error, with the function's name, as on the BEAM" do
      expected = agrees(:all, [unquote(form)])
      names = Fix.NotExported.private() ++ Fix.NotExported.absent()
      assert expected == for({m, f, a} <- names, do: {:undef, m, f, a})
    end
  end

  test "not caught, it ends the process" do
    assert catch_error(Fix.NotExported.uncaught()) == :undef
    r = model(:uncaught)
    assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
    assert Check.format(r) =~ ":undef"
  end

  for fun <- [:mapped, :caught, :guarded, :guarded_call, :spawned, :inside, :inside_agent] do
    if fun != :inside, do: @tag(:full)
    test("#{fun} agrees with the BEAM", do: agrees(unquote(fun)))
  end
end
