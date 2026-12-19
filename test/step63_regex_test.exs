defmodule GlaPlus.Step63RegexTest do
  @moduledoc """
  Regular expressions. `Regex` is Elixir's own module; what it asks `:re`
  for is answered by `GlaPlus.Models.Regex`, which is compared here with
  `:re.run/3` on generated patterns and subjects (on the BEAM, without
  TLC), and then through the model on a number of calls.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias GlaPlus.Models.Regex, as: Rx
  alias Fix.Rx, as: F

  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, F}

  setup_all do
    Loader.compile_file("test/fixtures/rx.ex")
    :ok
  end

  test "global retry of a nonempty alternative after an empty match" do
    pattern = ~S(\b|\s)
    options = [:global, {:capture, :first, :index}]
    assert Rx.run(pattern, [], "ab cd ", options) == :re.run("ab cd ", pattern, options)
  end

  @atoms ["a", "b", "A", "_", " ", "1", ".", "\\d", "\\w", "\\s", "\\D", "\\W", "\\S", "[ab]"] ++
           ["[^a]", "[a-c1]", "[\\d_]", "[[:alpha:]]", "[^\\w]", "[]a]", "[a-]", "\\.", "\\n"] ++
           ["-", "{", "x{", ","]

  defp pattern(0), do: Enum.random(@atoms)

  defp pattern(d) do
    case :rand.uniform(14) do
      x when x <= 4 ->
        pattern(0)

      5 ->
        pattern(d - 1) <> pattern(d - 1)

      6 ->
        pattern(d - 1) <> pattern(d - 1) <> pattern(d - 1)

      7 ->
        pattern(d - 1) <> "|" <> pattern(d - 1)

      8 ->
        "(" <>
          pattern(d - 1) <>
          ")" <>
          Enum.random(["", "*", "+", "?", "*?", "+?", "??", "{2}", "{1,2}", "{0,}", "{1,}?"])

      9 ->
        "(?:" <> pattern(d - 1) <> ")" <> Enum.random(["", "*", "+", "?", "{2,3}"])

      10 ->
        pattern(0) <> Enum.random(["*", "+", "?", "*?", "+?", "??", "{2}", "{0,2}", "{1,}"])

      11 ->
        Enum.random(["^", "$", "\\b", "\\B", "\\A", "\\z", "\\Z"])

      12 ->
        "(?<n" <> Integer.to_string(:rand.uniform(99)) <> ">" <> pattern(d - 1) <> ")"

      13 ->
        Enum.random(["(?=", "(?!"]) <> pattern(d - 1) <> ")"

      14 ->
        "(" <> pattern(d - 1) <> ")" <> pattern(0) <> "\\1"
    end
  end

  @compile_opts [[], [], [:caseless], [:multiline], [:dotall], [:caseless, :multiline]] ++
                  [[:unicode, :ucp], [:dotall, {:newline, :anycrlf}]]
  @run_opts [[], [], [{:capture, :none}], [:global], [:global, {:capture, :all, :binary}]] ++
              [[{:capture, :all, :binary}], [{:capture, :first, :index}]] ++
              [[{:capture, :all_but_first, :binary}], [{:capture, :all_names, :binary}]] ++
              [[:global, {:capture, :all_but_first, :index}], [{:offset, 1}]] ++
              [
                [:global, {:offset, 2}, {:capture, :all, :binary}],
                [{:capture, [1, 0, 3], :binary}]
              ] ++
              [[:global, {:capture, :first, :binary}], [{:capture, [], :binary}]] ++
              [[:global, {:capture, [], :index}], [{:capture, ["n1", :n2, 7], :binary}]]

  test "the matcher gives what :re.run/3 gives, on generated patterns and subjects" do
    n = String.to_integer(System.get_env("GLA_FUZZ_REGEX") || "20000")
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "1")
    :rand.seed(:exsss, {seed, 2, 3})

    results =
      for _ <- 1..n do
        p = pattern(:rand.uniform(3))

        s =
          for _ <- 1..(:rand.uniform(8) - 1)//1,
              into: "",
              do: <<Enum.random(~c"aabbA_ 1\n.-,{x")>>

        compile = Enum.random(@compile_opts)
        run = Enum.random(@run_opts)

        run =
          case List.keyfind(run, :offset, 0) do
            {:offset, o} when o > byte_size(s) -> []
            _ -> run
          end

        case :re.compile(p, compile) do
          {:error, _} ->
            :invalid

          {:ok, _} ->
            real = :re.run(s, p, compile ++ run)

            mine =
              try do
                Rx.run(p, compile, s, run)
              rescue
                # (GlaPlus.Prelude.unsupported/1 outside the model)
                ErlangError -> :unsupported
              end

            cond do
              mine == :unsupported -> :unsupported
              mine == real -> :same
              true -> {:different, p, s, compile, run, real, mine}
            end
        end
      end

    different = Enum.filter(results, &is_tuple/1)
    assert different == []
    # (the generator keeps to what the matcher has: nearly all are compared)
    # (about one in a hundred is a reference to its own group under a
    # repetition, which the matcher leaves to PCRE)
    assert Enum.count(results, &(&1 == :same)) > n * 0.985
  end

  defp in_model(fun, args) do
    r =
      Check.run(%{
        name: "rx_#{fun}",
        files: ["test/fixtures/rx.ex"],
        clients: [c1: {F, fun, args}],
        bounds: %{max_mailbox: 2, min_int: -10, max_int: 5000, max_timer_fires: 0},
        props: "scenarios/results_props.tla",
        observe: true
      })

    results =
      for obs <- r.terminals || [] do
        case Value.get(obs, {:mv, "c1"}) do
          ["ok", v] -> Value.to_elixir(v)
          ["exit", _] -> :exit
        end
      end

    {r, results}
  end

  for {fun, arg} <- [
        {:match, "AAb"},
        {:match, "ba"},
        {:op, "ab12"},
        {:op, "x"},
        {:run, "to: bob@example.com."},
        {:run, "nobody"},
        {:self_reference, "a"},
        {:run_index, "aabbba"},
        {:run_rest, "ac"},
        {:run_rest, "x"},
        {:named, "port=80;"},
        {:named, "none"},
        {:scan, "1a 2 3b"},
        {:scan_empty, "baac"},
        {:replace, "a=1, b=22"},
        {:replace_fun, "a1b2"},
        {:replace_once, "banana"},
        {:split, "a , b,c"},
        {:split, ""},
        {:split_opts, "-a-b-c"},
        {:split_captures, "a,b;c"},
        {:string_match, "abc"},
        {:string_match, "ab1"},
        {:string_replace, "banana"},
        {:string_split, "a1b1c"},
        {:compiled, "a"},
        {:compile_opts, "xa\n"},
        {:escape, "a.b"},
        {:escape, "a+b"}
      ] do
    @tag :tlc
    test "#{fun} #{inspect(arg)}: the BEAM's result" do
      fun = unquote(fun)
      arg = unquote(arg)
      {r, results} = in_model(fun, [arg])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [apply(F, fun, [arg])]
    end
  end

  # Review round 9 (GPT): `Regex.compile/2` took the success branch for
  # patterns PCRE refuses, in a run marked exhaustive. The model's check
  # may refuse more than PCRE does (that stops the run), never less.
  test "a pattern the model accepts is one :re.compile/1 accepts, on generated text" do
    n = String.to_integer(System.get_env("GLA_FUZZ_REGEX") || "20000") * 5
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "1")
    :rand.seed(:exsss, {seed, seed, seed})
    alphabet = ~c"aab()[]{},0123?*+|\\^$.<>:-P=!nx_ d"

    {accepted, wrong} =
      Enum.reduce(1..n, {0, []}, fn _, {ok, wrong} ->
        p = for(_ <- 1..:rand.uniform(9), do: Enum.random(alphabet)) |> List.to_string()

        model =
          try do
            Rx.check(p, [])
          catch
            _, _ -> :refused
          end

        cond do
          model != :ok -> {ok, wrong}
          match?({:ok, _}, :re.compile(p)) -> {ok + 1, wrong}
          true -> {ok, [p | wrong]}
        end
      end)

    assert wrong == []
    # (the comparison is not empty: most of what is valid is accepted)
    assert accepted > div(n, 4)
  end

  test "a leading group with a positive lookahead can change PCRE 8's starting position" do
    pattern = "((?=a))a\\1"

    if System.otp_release() < "28" do
      assert :re.run("a", pattern) == :nomatch
      assert {:match, _} = :re.run("a", pattern, [:no_start_optimize])
      assert refused?(pattern)
    else
      assert Rx.run(pattern, [], "a", []) == :re.run("a", pattern)
    end
  end

  test "collating elements and equivalence classes need a closing marker" do
    for p <- ["[[=:=]", "[[=a=]]", "[x[.a.]]", "[A-[:alpha:]]", "[A-[=a=]]", ~S([[=a\]x=])] do
      assert refused?(p), p
    end

    for p <- ["[[=]", "[[.a]", "[[=a]x=]", "[\\[=a=]", ~S([[=a\\]x=])] do
      assert Rx.run(p, [], "[.a=x", [:global]) == :re.run("[.a=x", p, [:global]), p
    end
  end

  test "patterns PCRE refuses are refused: by name" do
    for p <-
          ["(?<1>a)", "(?<x>a)(?<x>b)", "a{3,2}", "\\", "x{2}{3}", "a{65536}", "{2}", "[]-a]"] ++
            ["[:alpha:]", "^*", "(?<" <> String.duplicate("n", 33) <> ">a)"] do
      assert refused?(p), p
    end
  end

  defp refused?(p) do
    Rx.check(p, []) != :ok
  catch
    _, _ -> true
  end

  @tag :tlc
  test "Regex.compile/1 of a pattern PCRE refuses never takes the success branch" do
    for p <- ["(?<1>a)", "(?<x>a)(?<x>b)", "a{3,2}"] do
      assert F.compile_branch(p) == :rejected
      {r, _} = in_model(:compile_branch, [p])
      assert r.kind == :unsupported, Check.format(r)
    end

    {r, results} = in_model(:compile_branch, ["a{2,3}"])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [:accepted]
  end

  # The census counted every regular expression as translated (review
  # round 9, GPT). It asks the matcher now.
  test "the census: an expression the matcher does not have is a blocker of its function" do
    {:ok, core} = Loader.core(F)
    scope = {MapSet.new(), MapSet.new()}

    issues = fn name ->
      {_, def} = Enum.find(:cerl.module_defs(core), fn {n, _} -> :cerl.fname_id(n) == name end)

      :cerl_trees.fold(
        fn node, acc ->
          case GlaPlus.Survey.classify(node, F, scope) do
            {:issue, issue} -> [issue | acc]
            _ -> acc
          end
        end,
        [],
        def
      )
    end

    assert issues.(:match) == []
    assert issues.(:named) == []

    assert {:pure, "a regular expression the model's matcher does not have"} in issues.(
             :lookbehind
           )

    assert {:pure, "a regular expression the model's matcher does not have"} in issues.(
             :non_ascii
           )
  end

  @tag :tlc
  test "source, opts and names" do
    {r, results} = in_model(:source, [])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [F.source()]
  end

  @tag :tlc
  test "what the matcher does not have stops the run: lookbehind, text that is not ASCII" do
    for {fun, arg} <- [lookbehind: "ab", non_ascii: "é"] do
      {r, _} = in_model(fun, [arg])
      assert r.kind == :unsupported, Check.format(r)
    end
  end
end
