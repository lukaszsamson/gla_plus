defmodule GlaPlus.Step63RegexTest do
  @moduledoc """
  Regular expressions. `Regex` is Elixir's own module; what it asks `:re`
  for is answered by `GlaPlus.Models.Regex`, which is compared here with
  `:re.run/3` on generated patterns and subjects (on the BEAM, without
  TLC), and then through the model on a number of calls.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}
  alias GlaPlus.TLC.Value
  alias GlaPlus.Models.Regex, as: Rx
  alias Fix.Rx, as: F

  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, F}

  setup_all do
    Loader.compile_file("test/fixtures/rx.ex")
    {:ok, batches: ModelBatch.new()}
  end

  test "greedy character classes give bytes back to the suffix up to their minimum" do
    for pattern <- ["([a-c]+)ab", "([^z]*)ab", "([a-c]{2,})ab", "([ab]*)a?", "([ab]+)a?"],
        subject <- ["", "a", "ab", "aab", "abcab", "ABab", "zab"],
        flags <- [[], [:caseless]],
        options <- [[], [:global, {:capture, :all, :binary}]] do
      assert Rx.run(pattern, flags, subject, options) ==
               :re.run(subject, pattern, flags ++ options)
    end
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
    # repetition, which the matcher leaves to PCRE; one in a hundred more
    # begins with a lookahead and is caseless, left to PCRE; on OTP 27
    # about one in twenty begins with a lookahead, left to PCRE 8 there)
    share = if System.otp_release() < "28", do: 0.92, else: 0.97
    assert Enum.count(results, &(&1 == :same)) > n * share
  end

  @rx %{
    name: "rx",
    files: ["test/fixtures/rx.ex"],
    bounds: %{max_mailbox: 2, min_int: -10, max_int: 5000, max_timer_fires: 0}
  }

  defp in_model(fun, args) do
    r =
      Check.run(
        Map.merge(@rx, %{
          name: "rx_#{fun}",
          clients: [c1: {F, fun, args}],
          props: "scenarios/results_props.tla",
          observe: true
        })
      )

    results =
      for obs <- r.terminals || [] do
        case Value.get(obs, {:mv, "c1"}) do
          ["ok", v] -> Value.to_elixir(v)
          ["exit", _] -> :exit
        end
      end

    {r, results}
  end

  examples = [
    {:match, "AAb"},
    {:match, "ba"},
    {:op, "ab12"},
    {:op, "x"},
    {:run, "to: bob@example.com."},
    {:run, "nobody"},
    {:backtrack, "abCabc"},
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
  ]

  for group <- ModelBatch.indexed(for({fun, arg} <- examples, do: {fun, [arg]}), [1]),
      {i, fun, [arg]} <- group do
    @tag :tlc
    if arg not in ["ba"], do: @tag(:full)

    test "#{fun} #{inspect(arg)}: the BEAM's result", %{batches: batches} do
      fun = unquote(fun)
      arg = unquote(arg)
      {r, results} = ModelBatch.run(batches, @rx, F, unquote(Macro.escape(group)), unquote(i))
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

  # Review (OTP 27.3.4.6): only the shape above was refused, and the same
  # search optimization showed in its siblings, wherever the lookahead
  # stood before the first character matched.
  @first_lookahead ["(((?=a)))a", "(?:((?=a))a)", "(?:((?=a)))a", "((?=a)|(?=a))a"] ++
                     ["((?=a)(?=a))a", "((?=a)){1}a", "((?=a))+a", "((?=a)){1,2}a"] ++
                     ["(?:(?=a))a", "(?=a)a?a", "(?=a)(a|b)?a", "\\b(?!x)(?=a)()a"]

  # PCRE 8 keeps what a lookaround captured in an iteration that failed.
  @look_captures [{"(?:(?=(a?)).)+", " "}, {"(?:(?=(.))..)+", "abc"}] ++
                   [{"(?:(?!(a)a)(\\w))+", "baa"}, {"(?:(?=(\\w))\\w)+", "ab "}]

  test "PCRE 8: a lookahead before the first character, a capture in a repeated lookaround" do
    for p <- @first_lookahead do
      if System.otp_release() < "28" do
        assert :re.run("a", p) == :nomatch, p
        assert {:match, _} = :re.run("a", p, [:no_start_optimize]), p
        assert refused?(p), p
      else
        assert Rx.run(p, [], "a", []) == :re.run("a", p), p
      end
    end

    # (PCRE2 too, when the two characters differ in case under caseless)
    for p <- ["(?=a)b*A", "(?=A)b*a", "(?:((?:(?=a))b*))(?:(^))A"] do
      assert :re.run("A", p, [:caseless]) == :nomatch, p
      assert {:match, _} = :re.run("A", p, [:caseless, :no_start_optimize]), p
      assert_raise ErlangError, fn -> Rx.run(p, [:caseless], "A", []) end
    end

    for {p, s} <- @look_captures do
      opts = [{:capture, :all, :index}]

      if System.otp_release() < "28",
        do: assert(refused?(p), p),
        else: assert(Rx.run(p, [], s, opts) == :re.run(s, p, opts), p)
    end

    # (what stays accepted on OTP 27: a lookahead after a character, one
    # whose first character PCRE takes from the text, a capture in a
    # lookaround that is not repeated)
    for {p, s} <-
          [{"(?=a)a", "a"}, {"\\b(?!b)(?=a)a(?=a)", "aa"}, {"a(?=a)a?a", "aa"}] ++
            [{"a(?=(a))ax|a(a)", "aa"}, {"(?:a(?=(a))x|a)", "aa"}, {"_?a(?=(a))", "aa"}] do
      opts = [{:capture, :all, :index}]
      assert Rx.run(p, [], s, opts) == :re.run(s, p, opts), p
    end
  end

  @tag :tlc
  @tag :full
  test "a skipped alternative can change the start of the search on PCRE2" do
    {r, results} = in_model(:skipped, ["x"])

    if System.otp_release() < "28" do
      assert F.skipped("x") == [""]
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [F.skipped("x")]
    else
      assert F.skipped("x") == nil
      assert r.kind == :unsupported, Check.format(r)
    end
  end

  test "a zero count on a group with alternatives can give a spurious anchor or first byte" do
    for {p, s} <- [{"(?:a|(?=b)){0,0}", "x"}, {"(|^){0}x", "ax"}, {"((a|(?=b)){0})", "x"}] do
      if System.otp_release() < "28" do
        assert Rx.run(p, [], s, []) == :re.run(s, p), p
      else
        assert :re.run(s, p) == :nomatch, p
        assert refused?(p), p
      end
    end

    # Even a plain character in the second branch can affect the search
    # inside a lookahead. On OTP 27 the leading lookahead is itself refused.
    assert refused?("(?=(a|b){0})")

    for p <- ["(ab){0}", "(a|b){0,1}", "a{0}b", "((a|b)){0}"] do
      assert Rx.run(p, [], "ab", [:global]) == :re.run("ab", p, [:global]), p
    end
  end

  test "a zero count still leaves the next lookahead at the start" do
    p = "x{0}(?=a)b*A"
    assert :re.run("A", p, [:caseless]) == :nomatch
    assert {:match, _} = :re.run("A", p, [:caseless, :no_start_optimize])
    assert_raise ErlangError, fn -> Rx.run(p, [:caseless], "A", []) end
  end

  test "a multiline anchor following a positive lookahead changes PCRE 8's search" do
    for p <- ["(?=b)^b[^a]", "(?=b)^(?!a)b", "(?=b)\\b^b"] do
      subject = "b a\n"
      opts = [:multiline]

      if System.otp_release() < "28" do
        assert :re.run(subject, p, opts) == :nomatch
        assert {:match, _} = :re.run(subject, p, [:no_start_optimize | opts])
        assert_raise ErlangError, fn -> Rx.run(p, opts, subject, []) end
      else
        assert Rx.run(p, opts, subject, []) == :re.run(subject, p, opts)
      end

      assert Rx.run(p, [], subject, []) == :re.run(subject, p)
    end

    assert Rx.run("^(?=b)b", [:multiline], "b", []) == {:match, [{0, 1}]}
  end

  # Nested assertions and groups, the shapes the generators above rarely
  # make: lookahead and lookbehind (positive and negative), groups of
  # both kinds, alternation, every kind of quantifier, references and
  # anchors, nested up to five deep, on short texts of few characters.
  # Compared on run (with captures), and on what Regex.replace/4 and
  # Regex.split/3 make of it. GLA_FUZZ_NESTED patterns (default 3000000,
  # about a minute on 12 cores; scripts/fuzz.sh runs more).
  @nested_atoms ["a", "b", "_", "a", "b", ".", "\\w", "[ab]", "[^a]", "", "a?", "b*", "\\1"] ++
                  ["\\2", "^", "$", "\\b", "\\B", "A"]

  @nested_counts ["", "", "*", "+", "?", "*?", "+?", "??", "{1}", "{2}", "{1,2}", "{0,2}"] ++
                   ["{2,}", "{1,2}?", "{0,1}"]

  defp nested(0), do: Enum.random(@nested_atoms)

  defp nested(d) do
    case :rand.uniform(16) do
      x when x <= 2 ->
        nested(0)

      3 ->
        nested(d - 1) <> nested(d - 1)

      4 ->
        nested(d - 1) <> nested(d - 1) <> nested(d - 1)

      5 ->
        nested(d - 1) <> "|" <> nested(d - 1)

      6 ->
        "(" <> nested(d - 1) <> ")" <> Enum.random(@nested_counts)

      7 ->
        "(?:" <> nested(d - 1) <> ")" <> Enum.random(@nested_counts)

      8 ->
        "(?=" <> nested(d - 1) <> ")"

      9 ->
        "(?!" <> nested(d - 1) <> ")"

      # (lookbehind is refused: one in four, so that most are compared)
      10 ->
        if :rand.uniform(4) == 1,
          do:
            Enum.random(["(?<=", "(?<!"]) <> Enum.random(["a", "b", "\\w", "[ab]", "a|b"]) <> ")",
          else: Enum.random(["(?=", "(?!"]) <> nested(0) <> ")"

      # a group that holds only an assertion, then more
      11 ->
        {open, close} =
          Enum.random([{"((?=", "))"}, {"((?!", "))"}, {"((?:(?=", ")))"}, {"(?:((?=", ")))"}])

        open <> nested(d - 1) <> close <> Enum.random(@nested_counts) <> nested(d - 1)

      12 ->
        "(?:" <> Enum.random(["(?=", "("]) <> nested(d - 1) <> "))" <> nested(d - 1)

      13 ->
        "(" <> nested(d - 1) <> ")" <> nested(d - 1) <> "\\1"

      14 ->
        "(?:" <> nested(d - 1) <> "|" <> nested(d - 1) <> ")" <> Enum.random(@nested_counts)

      # (a quantified assertion is refused)
      15 ->
        Enum.random(["a", "b", "_", ".", "\\w", "[ab]", "[^a]", "\\1", "A", "()"]) <>
          Enum.random(@nested_counts)

      # a capture inside a lookaround, repeated
      16 ->
        "(?:" <>
          Enum.random(["(?=(", "(?!("]) <>
          nested(d - 1) <> "))" <> nested(d - 1) <> ")" <> Enum.random(@nested_counts)
    end
  end

  @nested_compile [[], [], [:caseless], [:multiline], [:dotall]]
  @nested_run [[], [:global], [{:capture, :all, :index}], [:global, {:capture, :all, :index}]] ++
                [[{:capture, :all, :binary}], [:global, {:capture, :all_but_first, :binary}]]

  # Regex.replace/4 and Regex.split/3 from the matches :re.run/3 gives
  # them (as Elixir's regex.ex does it): <\1> for each match; the parts
  # between the matches.
  defp replaced(s, matches), do: replaced(s, 0, matches) |> IO.iodata_to_binary()
  defp replaced(s, at, []), do: binary_part(s, at, byte_size(s) - at)

  defp replaced(s, at, [[{pos, len} | groups] | rest]) do
    one =
      case groups do
        [{g, l} | _] when g >= 0 -> binary_part(s, g, l)
        _ -> ""
      end

    [binary_part(s, at, pos - at), "<", one, ">" | replaced(s, pos + len, rest)]
  end

  defp parts(s, at, []), do: [binary_part(s, at, byte_size(s) - at)]

  defp parts(s, at, [[{pos, len}] | rest]) do
    if pos < at or (pos == at and at != 0 and len == 0),
      do: parts(s, pos + len, rest),
      else: [binary_part(s, at, pos - at) | parts(s, pos + len, rest)]
  end

  defp nested_case(p, compile, s, run) do
    case :re.compile(p, compile) do
      {:error, _} ->
        if refused?(p), do: :invalid, else: {:accepted, p}

      {:ok, _} ->
        mine =
          try do
            {Rx.run(p, compile, s, run),
             Rx.run(p, compile, s, [:global, {:capture, :all, :index}]),
             Rx.run(p, compile, s, [:global, {:capture, :first, :index}])}
          rescue
            ErlangError -> :unsupported
          end

        cond do
          mine == :unsupported -> :unsupported
          nested_limit?(p, compile, s, run) -> :limit
          true -> nested_compare(p, compile, s, run, mine)
        end
    end
  end

  # (PCRE's match limit: a search it gives up, which :re.run/3 reports
  # as no match without report_errors. Counted, not compared. With
  # report_errors and global, re.erl of OTP 28 and 29 raises a
  # CaseClauseError for it.)
  defp nested_limit?(p, compile, s, run) do
    Enum.any?([run, [:global]], fn opts ->
      try do
        match?({:error, _}, :re.run(s, p, compile ++ [:report_errors | opts]))
      rescue
        CaseClauseError -> true
      end
    end)
  end

  defp nested_compare(p, compile, s, run, mine) do
    {run_mine, all_mine, first_mine} = mine
    regex = Regex.compile!(p, compile)
    all_real = :re.run(s, p, compile ++ [:global, {:capture, :all, :index}])
    first_real = :re.run(s, p, compile ++ [:global, {:capture, :first, :index}])

    from = fn
      :nomatch, _f -> nil
      {:match, ms}, f -> f.(ms)
    end

    real = {
      :re.run(s, p, compile ++ run),
      all_real,
      first_real,
      Regex.replace(regex, s, "<\\1>"),
      Regex.split(regex, s)
    }

    model = {
      run_mine,
      all_mine,
      first_mine,
      from.(all_mine, &replaced(s, &1)) || s,
      # (an empty text is split without matching)
      if(s == "", do: [""], else: from.(first_mine, &parts(s, 0, &1)) || [s])
    }

    if model == real, do: :same, else: {:different, p, s, compile, run, real, model}
  end

  @tag :full
  test "the matcher gives what :re.run/3 gives, on nested assertions and groups" do
    n = String.to_integer(System.get_env("GLA_FUZZ_NESTED") || "3000000")
    seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "1")
    chunks = System.schedulers_online()

    results =
      Task.async_stream(
        1..chunks,
        fn k ->
          :rand.seed(:exsss, {seed, k, 51})

          for _ <- 1..div(n + chunks - 1, chunks) do
            p = nested(:rand.uniform(5))
            s = for _ <- 1..(:rand.uniform(7) - 1)//1, into: "", do: <<Enum.random(~c"aab_ A\n")>>
            compile = Enum.random(@nested_compile)
            run = Enum.random(@nested_run)
            # (a few in a million take the matcher seconds, by nested
            # repetitions of what matches nothing: counted, not compared)
            task = Task.async(fn -> nested_case(p, compile, s, run) end)

            case Task.yield(task, 2000) || Task.shutdown(task, :brutal_kill) do
              {:ok, result} -> result
              nil -> :slow
            end
          end
        end,
        timeout: :infinity
      )
      |> Enum.flat_map(fn {:ok, rs} -> rs end)

    counts = Enum.frequencies_by(results, fn r -> if is_tuple(r), do: elem(r, 0), else: r end)
    compiled = Enum.count(results, &(&1 != :invalid))
    refused = Map.get(counts, :unsupported, 0)

    IO.puts(
      "nested OTP #{System.otp_release()} seed #{seed}: #{inspect(counts)}, " <>
        "refused #{refused} of #{compiled} valid (#{Float.round(100 * refused / max(compiled, 1), 1)}%)"
    )

    assert Enum.filter(results, &is_tuple/1) |> Enum.take(20) == []
    # (most of what PCRE compiles is compared, not refused)
    assert Map.get(counts, :same, 0) > compiled * 0.4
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
  @tag :full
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
  @tag :full
  test "what the matcher does not have stops the run: lookbehind, text that is not ASCII" do
    for {fun, arg} <- [lookbehind: "ab", non_ascii: "é"] do
      {r, _} = in_model(fun, [arg])
      assert r.kind == :unsupported, Check.format(r)
    end
  end
end
