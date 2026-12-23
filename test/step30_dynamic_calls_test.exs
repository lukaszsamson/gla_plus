defmodule GlaPlus.Step30DynamicCallsTest do
  @moduledoc """
  Calls whose target is known only when they run: `apply/3`, `apply/2`,
  a module or a function name held in a variable, `function_exported?/3`.
  Compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.Dyn
  alias Fix.Dyn.{A, B}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Dyn, A, B]}

  setup_all do
    Loader.compile_file("test/fixtures/dyn.ex")
    :ok
  end

  defp run(name, clients) do
    r =
      Check.run(%{
        name: "dyn_#{name}",
        files: ["test/fixtures/dyn.ex"],
        clients: clients,
        bounds: %{max_mailbox: 4, min_int: 0, max_int: 50, max_timer_fires: 0},
        props: "scenarios/results_props.tla",
        observe: true
      })

    results =
      for obs <- r.terminals || [] do
        for {c, _} <- clients do
          case Value.get(obs, {:mv, "#{c}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", _] -> :exit
          end
        end
      end

    {r, Enum.sort(results)}
  end

  for {name, fun, args} <- [
        {"apply3_a", :run, [A, 1]},
        {"apply3_b", :run, [B, 1]},
        {"apply3_name", :run, [A, :other, 1]},
        {"apply3_name_b", :run, [B, :handle, 3]},
        {"direct", :direct, [B, 4]},
        {"apply2", :call_fun, [5]},
        {"optional_yes", :describe, [A, 1]},
        {"optional_no", :describe, [B, 1]},
        {"known", :known, []},
        {"list1", :run_list, [B, :handle, [3]]},
        {"list2", :run_list, [B, :handle, [3, 4]]},
        {"fun_list", :call_list, [[9, 4]]},
        {"iolist", :pieces, ["ann", 7]}
      ] do
    if name not in ["iolist"], do: @tag(:full)

    test name do
      fun = unquote(fun)
      args = unquote(Macro.escape(args))
      {r, results} = run(unquote(name), c1: {Dyn, fun, args})
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[apply(Dyn, fun, args)]]
    end
  end

  @tag :full
  test "the function that is chosen has an effect" do
    for mod <- [A, B] do
      {r, results} =
        run("tell_#{mod |> Module.split() |> List.last()}",
          c1: {Dyn, :tell, [mod, {:pid, :c2}]},
          c2: {Dyn, :note, []}
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[:told, if(mod == A, do: :from_a, else: :from_b)]]
    end
  end

  test "a name that no module of the scenario exports stops the run, it is not guessed" do
    {r, _} = run("missing", c1: {Dyn, :run, [A, :nothing_like_this, 1]})
    assert r.kind == :unsupported, Check.format(r)
    # (the name is given, but no function has it: nothing can be meant)
    assert r.reason =~ "call of a function held in a variable"
  end

  test "apply/3 with a list that fits no function fails as on the BEAM" do
    {r, _} = run("list_bad", c1: {Dyn, :run_list, [B, :handle, [1, 2, 3]]})
    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "not an exported function of the scenario"
  end

  test "apply/2 of a closure with an effect, the arguments in a list (review round 5)" do
    {r, results} =
      run("tell_list", c1: {Dyn, :tell_list, [{:pid, :c2}, [1, 2]]}, c2: {Dyn, :note, []})

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[:told, 3]]
  end
end
