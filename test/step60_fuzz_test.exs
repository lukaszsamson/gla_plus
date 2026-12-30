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
  alias GlaPlus.{Fuzz, ModelBatch}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 3_600_000

  setup_all do
    {:ok, regressions: ModelBatch.new()}
  end

  # ExUnit prints the captured log on failure, including when a generator
  # raises before the comparison assertion.
  defp seed(default) do
    require Logger
    seed = env("GLA_FUZZ_SEED", default)
    Logger.info("GLA_FUZZ_SEED=#{seed}")
    seed
  end

  defp env(name, default), do: String.to_integer(System.get_env(name) || default)

  test "a seed replays a varied sample, including the prefix of a longer run" do
    for generator <- [Fuzz.statement(), Fuzz.Proc.statement()] do
      sample = Fuzz.sample(generator, 120, 7)
      assert length(sample) == 120
      assert Fuzz.sample(generator, 12, 7) == Enum.take(sample, 12)
      assert Fuzz.sample(generator, 120, 7) == sample
      refute Fuzz.sample(generator, 120, 8) == sample
      assert length(Enum.uniq(Enum.drop(sample, 100))) > 1
    end
  end

  test "generated calls of library functions: the BEAM's result, statement by statement" do
    programs = env("GLA_FUZZ_PROGRAMS", "3")
    seed = seed("20261129")

    results =
      StreamData.list_of(Fuzz.statement(), length: 25)
      |> Fuzz.sample(programs, seed)
      |> Enum.flat_map(fn statements ->
        outcomes = Fuzz.compare(statements, bisect: true)
        assert length(outcomes) == length(statements)
        Enum.zip(statements, outcomes)
      end)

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

  @tag :full
  test "generated protocols between processes: the BEAM's one outcome and no other" do
    statements = env("GLA_FUZZ_PROTOCOLS", "12")
    seed = seed("20261129")

    results =
      Fuzz.Proc.statement()
      |> Fuzz.sample(statements, seed)
      |> Fuzz.Proc.compare_choices([])

    bad = for {s, r} <- results, r != :same, do: {s, r}

    assert bad == [],
           Enum.map_join(bad, "\n", fn {s, r} -> "#{s}\n   #{inspect(r, limit: 80)}" end)
  end

  # async_signals: true gives a program more outcomes (a death and its
  # messages are no longer one moment). The BEAM's has to be one of them.
  @tag :full
  test "generated protocols with async_signals: the BEAM's outcome is one of the model's" do
    statements = env("GLA_FUZZ_PROTOCOLS", "8")
    seed = seed("20261130")

    results =
      Fuzz.Proc.statement()
      |> Fuzz.sample(statements, seed)
      |> Fuzz.Proc.compare_choices(race: true, async_signals: true)

    bad = for {s, r} <- results, r != :same, do: {s, r}

    assert bad == [],
           Enum.map_join(bad, "\n", fn {s, r} -> "#{s}\n   #{inspect(r, limit: 80)}" end)
  end

  test "found by the generator of protocols: Process.register/2 fails with an ArgumentError" do
    source = """
    isolated(fn ->
      Process.register(self(), :fz_a)
      try do Process.register(self(), :fz_b) catch :error, r -> {:error, r} end
    end)
    """

    assert Fuzz.Proc.compare([source]) == [:same]
  end

  # The DOWN message of a monitor of a process that is gone arrives some
  # time after the call (on the BEAM a `receive ... after 0` right after
  # it finds nothing 1996 times in 2000, and the message 4 times). The
  # model has both; what the BEAM does here has to be one of them, and
  # where the BEAM has one outcome only, the model too.
  @dead "{pid, r0} = spawn_monitor(fn -> :ok end)\n  _ = down(r0)\n  r = Process.monitor(pid)\n  "
  @none "receive do {:DOWN, _, _, _, _} -> :more after 0 -> :none end"
  for {name, body, race} <- [
        {"[:flush, :info]", "a = Process.demonitor(r, [:flush, :info])\n  {a, #{@none}}", true},
        {"[:info]", "a = Process.demonitor(r, [:info])\n  {a, #{@none}}", true},
        {"no options", "a = Process.demonitor(r)\n  {a, #{@none}}", true},
        {"twice", "{Process.demonitor(r, [:info]), Process.demonitor(r, [:info])}", true},
        {"after the message was taken",
         "x = down(r)\n  {x, Process.demonitor(r, [:info]), Process.demonitor(r, [:flush, :info])}",
         false},
        {"[:flush] and nothing is left", "a = Process.demonitor(r, [:flush])\n  {a, #{@none}}",
         false}
      ] do
    if name not in ["no options"], do: @tag(:full)

    test "demonitor of a monitor of a process that is gone: #{name}" do
      source = "isolated(fn ->\n  " <> @dead <> unquote(body) <> "\nend)\n"
      assert Fuzz.Proc.compare([source], race: unquote(race)) == [:same]
    end
  end

  # Step 37: functions the census found in many modules.
  test "is_port, bnot, lists of characters, more of String and :binary: the BEAM's results" do
    statements = [
      ~S|is_port(self())|,
      ~S|:erlang.is_port(3)|,
      ~S|:erlang.bnot(5)|,
      ~S|:erlang.bnot(-1)|,
      ~S|:erlang.bnot(:a)|,
      ~S|:erlang.integer_to_list(-42)|,
      ~S|:erlang.integer_to_list(:a)|,
      ~S|:erlang.list_to_integer(~c"+17")|,
      ~S|:erlang.list_to_integer(~c"1x")|,
      ~S|:erlang.list_to_integer("12")|,
      ~S|:erlang.atom_to_list(:ok)|,
      ~S|:erlang.atom_to_list("ok")|,
      ~S|:erlang.list_to_atom(~c"ok")|,
      ~S|:erlang.list_to_existing_atom(~c"ok")|,
      ~S|:erlang.list_to_atom([:a])|,
      ~S|String.downcase("AbC", :ascii)|,
      ~S|String.upcase("AbC", :default)|,
      ~S|String.replace_leading("aaab", "a", "xy")|,
      ~S|String.replace_leading("aab", "aa", "")|,
      ~S|String.replace_trailing("baaa", "a", "xy")|,
      ~S|String.replace_trailing("abab", "ab", "c")|,
      ~S|String.replace_leading("b", "a", "x")|,
      ~S|String.valid?("aé")|,
      ~S|String.valid?(<<255>>)|,
      ~S|String.valid?(:a)|,
      ~S|String.split(" a  b\tc\n")|,
      ~S|String.split("")|,
      ~S|:binary.matches("abcabcab", "ab")|,
      ~S|:binary.matches("aaaa", "aa")|,
      ~S|:binary.matches("abc", "x")|,
      ~S|:binary.matches("abc", "")|,
      ~S|Process.set_label({:conn, 1})|,
      ~S|:binary.copy("ab", 3)|,
      ~S|:erlang.fun_info(fn a, b -> a + b end, :arity)|
    ]

    results = Fuzz.compare(statements)
    bad = for {s, r} <- Enum.zip(statements, results), r != :same, do: {s, r}
    assert bad == []
  end

  # What the generator found, kept as written: each is the BEAM's result.
  cases = [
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
  ]

  fast = ["KeyError from Map.fetch!/2"]

  for group <- ModelBatch.groups(cases, fast), {{name, _}, i} <- Enum.with_index(group) do
    if name not in fast, do: @tag(:full)
    statements = Enum.map(group, &elem(&1, 1))

    test "found by the generator: #{name}", %{regressions: table} do
      statements = unquote(statements)

      results =
        ModelBatch.fetch(table, statements, fn -> Fuzz.compare(statements, choices: true) end)

      assert Enum.fetch!(results, unquote(i)) == :same
    end
  end
end
