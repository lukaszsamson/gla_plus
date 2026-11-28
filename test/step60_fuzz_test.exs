defmodule GlaPlus.Step60FuzzTest do
  @moduledoc """
  Generated programs, run on the BEAM and in the model
  (`GlaPlus.Fuzz`): calls of library functions with small generated
  arguments. A statement has one result on the BEAM, so the model must
  have that one.

  Here: a fixed seed and a few programs, as a regression test of what
  the generator has found so far. For a longer hunt:

      GLA_FUZZ_PROGRAMS=40 GLA_FUZZ_SEED=7 mix test test/step60_fuzz_test.exs

  A statement the model does not have (`unsupported`) is not a failure;
  what was unsupported is printed with `GLA_FUZZ_REPORT=1`.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 3_600_000

  defp env(name, default), do: String.to_integer(System.get_env(name) || default)

  test "generated calls of library functions: the BEAM's result, statement by statement" do
    programs = env("GLA_FUZZ_PROGRAMS", "3")
    seed = env("GLA_FUZZ_SEED", "20261129")
    :rand.seed(:exsss, {seed, seed, seed})

    results =
      StreamData.list_of(Fuzz.statement(), length: 25)
      |> Enum.take(programs)
      |> Enum.flat_map(fn statements -> Enum.zip(statements, Fuzz.compare(statements)) end)

    different = for {s, {:different, beam, model}} <- results, do: {s, beam, model}
    unsupported = for {s, {:unsupported, reason}} <- results, do: {s, reason}

    if System.get_env("GLA_FUZZ_REPORT") do
      IO.puts(
        "\n#{length(results)} statements: #{length(different)} different, #{length(unsupported)} unsupported"
      )

      unsupported
      |> Enum.group_by(fn {_, r} -> r |> String.replace(~r/ at .*$/s, "") end, &elem(&1, 0))
      |> Enum.sort_by(fn {_, s} -> -length(s) end)
      |> Enum.each(fn {reason, [s | _] = all} -> IO.puts("  #{length(all)}x #{reason}: #{s}") end)
    end

    assert different == [],
           Enum.map_join(different, "\n", fn {s, beam, model} ->
             "#{s}\n   BEAM  #{inspect(beam)}\n   model #{inspect(model)}"
           end)

    # most of what is generated is in the model
    assert length(unsupported) * 4 < length(results)
  end

  # What the generator found, kept as written: each is the BEAM's result.
  for {name, source} <- [
        {"KeyError from a map update", ~S[%{%{nil: :ok} | a: "Abc"}]},
        {"KeyError from :maps.get/2", ~S[:maps.get(:b, %{true: 5})]},
        {"KeyError from Map.fetch!/2", ~S[Map.fetch!(%{3 => true}, true)]},
        {"BadMapError", ~S[:maps.keys(" x ")]},
        {"FunctionClauseError from a library function", ~S[List.flatten("ab")]},
        {"FunctionClauseError from lists:reverse/1", ~S[:lists.reverse(-2)]},
        {"FunctionClauseError from lists:seq/2", ~S[:lists.seq(4, 2)]},
        {"list_to_binary of a binary", ~S[:erlang.list_to_binary("a,b")]},
        {"MatchError", ~S[(fn x -> {:ok, _} = x end).(:no)]},
        {"CaseClauseError", ~S[(fn x -> case x do 1 -> :one end end).(2)]},
        {"WithClauseError", ~S[(fn x -> with {:ok, v} <- x do v else :never -> 0 end end).(:no)]},
        {"BadFunctionError", ~S[(fn f -> f.() end).(:not_a_function)]},
        {"BadArityError", ~S[(fn f -> f.(1, 2) end).(fn x -> x end)]},
        {"BadBooleanError", ~S[(fn x -> x and true end).(1)]},
        {"CondClauseError", ~S[(fn x -> cond do x == 1 -> :one end end).(2)]},
        {"Tuple.insert_at/3", ~S[Tuple.insert_at({:ok}, 1, :x)]},
        {"Tuple.duplicate/2", ~S[Tuple.duplicate(-3, 2)]},
        {"String.duplicate/2", ~S[String.duplicate("12", 3)]},
        {"Integer.floor_div/2 by zero", ~S[Integer.floor_div(5, 0)]},
        {"Integer.gcd/2", ~S[Integer.gcd(2, 6)]},
        {"inspect of a map with atom keys", ~S[inspect(%{a: 5})]},
        {"inspect of a keyword list", ~S|inspect([a: 1, b: [c: 2]])|},
        {"inspect of a list of characters", ~S|inspect([97, 98, 10])|},
        {"inspect of a string with a quote and a newline", ~S|inspect("a\"b\n")|},
        {"inspect of mixed keys", ~S|inspect(%{:a => 1, 2 => 3})|}
      ] do
    test "found by the generator: #{name}" do
      assert Fuzz.compare([unquote(source)]) == [:same]
    end
  end
end
