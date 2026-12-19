defmodule GlaPlus.Step73Models2Test do
  @moduledoc """
  Review round 11 (BUGS_FABLE E5, E6, E7; BUGS_ASTRA 15): three more
  places where a model written by hand gave a pass with a result the
  BEAM does not have. Each was run on the BEAM first; each case here is
  compared with it.

    * `:global.set_lock/2,3` and `del_lock/2` with an empty list of
      nodes took and released the lock of this node. `global.erl` does
      nothing for an empty list.
    * `Task.async_stream` asked its input for the element at an index,
      which ran an input with effects from its start for every element.
      It holds the suspended enumeration now, as
      `Task.Supervised.stream/7` does.
    * The matcher of regular expressions: `[[:upper:]]` and
      `[[:lower:]]` with `caseless` and `ucp` (they are properties then,
      which caseless does not widen), a repetition with an upper bound
      whose body can match nothing (PCRE makes copies of it), and two
      kinds of pattern that are refused now: a range that begins with a
      class (`[\\d-z]`, PCRE refuses it too) and a reference to the
      group it stands in where that is under a repetition (`(\\1a|)+`).
      And one the wider generator found: the first turn of `x+` that
      matches nothing ends the loop, as a later one does.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz
  alias GlaPlus.Models.Regex, as: Rx

  @moduletag :capture_log
  @moduletag timeout: 900_000

  describe ":global" do
    @describetag :tlc

    test "an empty list of nodes locks nothing and releases nothing" do
      source = """
      isolated(fn ->
        me = self()
        a = :global.set_lock({:fz_e, :me}, [])
        a2 = :global.set_lock({:fz_e, :me}, [], 0)
        spawn(fn -> send(me, {:b, :global.set_lock({:fz_e, :you}, [node()], 0)}); receive do :stop -> :ok end end)
        b = receive do {:b, x} -> x end
        c = :global.del_lock({:fz_e, :you}, [])
        d = :global.set_lock({:fz_e, :me}, [node()], 0)
        {a, a2, b, c, d}
      end)
      """

      assert Fuzz.Proc.compare([source]) == [:same]
    end

    test "del_lock/2 with an empty list leaves the caller's own lock" do
      source = """
      isolated(fn ->
        me = self()
        a = :global.set_lock({:fz_f, :me}, [node()], 0)
        b = :global.del_lock({:fz_f, :me}, [])
        spawn(fn -> send(me, {:c, :global.set_lock({:fz_f, :you}, [node()], 0)}) end)
        c = receive do {:c, x} -> x end
        :global.del_lock({:fz_f, :me}, [node()])
        {a, b, c}
      end)
      """

      assert Fuzz.Proc.compare([source]) == [:same]
    end

    test "a malformed node list raises badarg" do
      sources =
        for nodes <- ["%{}", "[:ok, 42]"] do
          "isolated(fn -> try do :global.set_lock({:fz_g, :me}, #{nodes}, 0) catch :error, r -> r end end)"
        end

      assert Fuzz.Proc.compare(sources) == [:same, :same]
    end

    test "a non-distributed node ignores unreachable lock servers" do
      source = """
      isolated(fn -> :global.set_lock({:fz_g, :me}, [:"other@host"], 0) end)
      """

      assert Fuzz.Proc.compare([source]) == [:same]
    end
  end

  describe "Task.async_stream" do
    @describetag :tlc

    test "an input with effects is enumerated once" do
      source = """
      isolated(fn ->
        r = Task.async_stream(
              Stream.map([1, 2, 3], fn x -> Process.put(:n, (Process.get(:n) || 0) + 1); x end),
              &(&1 * 2), max_concurrency: 1) |> Enum.to_list()
        {r, Process.get(:n)}
      end)
      """

      assert Fuzz.Proc.compare([source]) == [:same]
    end

    test "Stream.resource/3 as the input: its start and its end run once" do
      source = """
      isolated(fn ->
        input = Stream.resource(
          fn -> Process.put(:started, (Process.get(:started) || 0) + 1); 1 end,
          fn n -> if n > 3, do: {:halt, n}, else: {[n], n + 1} end,
          fn _ -> Process.put(:ended, (Process.get(:ended) || 0) + 1) end)
        r = Task.async_stream(input, &(&1 + 10), max_concurrency: 2) |> Enum.to_list()
        {r, Process.get(:started), Process.get(:ended)}
      end)
      """

      assert Fuzz.Proc.compare([source]) == [:same]
    end

    test "a stream that is halted early ends its input" do
      source = """
      isolated(fn ->
        input = Stream.resource(
          fn -> 1 end,
          fn n -> Process.put(:asked, n); {[n], n + 1} end,
          fn _ -> Process.put(:ended, true) end)
        r = Task.async_stream(input, &(&1 + 10), max_concurrency: 1) |> Enum.take(2)
        {r, Process.get(:asked), Process.get(:ended)}
      end)
      """

      assert Fuzz.Proc.compare([source]) == [:same]
    end

    test "an input that raises: the stream closes, the error is the caller's" do
      source = """
      isolated(fn ->
        input = Stream.map([1, 2, 3], fn x -> if x == 2, do: raise("no"), else: x end)
        try do
          Task.async_stream(input, &(&1 + 10), max_concurrency: 1) |> Enum.to_list()
        rescue
          e in RuntimeError -> {:raised, e.message}
        end
      end)
      """

      assert Fuzz.Proc.compare([source]) == [:same]
    end
  end

  describe "regular expressions" do
    defp both(pattern, opts, subject, run) do
      mine =
        try do
          Rx.run(pattern, opts, subject, run)
        rescue
          # (GlaPlus.Prelude.unsupported/1 outside the model)
          ErlangError -> :unsupported
        end

      {mine, :re.run(subject, pattern, opts ++ run)}
    end

    test "[[:upper:]] and [[:lower:]] with caseless: widened without ucp, not with it" do
      for {p, s} <- [
            {"[[:upper:]]", "b"},
            {"[[:lower:]]+", "aB"},
            {"[[:lower:]]", "B"},
            {"[^[:upper:]]", "b"},
            {"[^[:lower:]]+", "aB"},
            {"[[:upper:]b]+", "aBb"},
            {"[[:alpha:]]+", "aB"},
            {"[A-Z]+", "aB"}
          ],
          opts <- [[:caseless], [:caseless, :unicode, :ucp], [:unicode, :ucp], []] do
        {mine, real} = both(p, opts, s, [{:capture, :all, :binary}])
        assert mine == real, "#{p} #{inspect(opts)} on #{inspect(s)}"
      end
    end

    test "global retry of repeated empty alternatives and a consuming backreference" do
      for p <- ["(?:((|){0,3}){2,4}){2}", "(?=(_))|(?=(_))\\2", "(|_){1,2}?"] do
        {mine, real} = both(p, [:dotall], "_", [:global, {:capture, :all, :index}])
        assert mine == real, p
      end
    end

    test "a repetition with an upper bound is copies: an empty one does not end it" do
      for {p, s} <- [
            {"(?:()|b){0,2}c", "bc"},
            {"(?:(a)|()){1,3}b", "ab"},
            {"(|a){0,3}", "aa"},
            {"(a|){2,4}?b", "aab"},
            {"(?:()|b)*c", "bc"},
            {"(a?){0,3}a", "aaa"}
          ] do
        {mine, real} = both(p, [], s, [{:capture, :all, :index}])
        assert mine == real, "#{p} on #{inspect(s)}"
      end
    end

    test "refused: a range that begins with a class, a reference into its own group" do
      for p <- ["[\\d-z]", "[[:alpha:]-z]", "[\\w-a]", "[\\s-\\d]"] do
        # (PCRE2, from OTP 28, refuses these; the PCRE before it takes
        # the - as a character. The model refuses them on both.)
        if System.otp_release() >= "28", do: assert({:error, _} = :re.compile(p))
        assert refused?(p), p
      end

      # (a - before the ] is a character, there as here)
      for p <- ["[\\d-]", "[[:alpha:]-]"] do
        {mine, real} = both(p, [], "a-1", [:global, {:capture, :all, :binary}])
        assert mine == real, p
      end

      for p <- ["(\\1a|)+", "(a\\1*)", "(?<n>b|\\1)*", "(?:(\\1))?", "(a|\\1{0,3})b"] do
        assert refused?(p), p
      end

      # (entered once, the group is not set: the reference fails)
      for p <- ["(a)\\1", "(a\\1|b)c", "((\\1)|a)"] do
        {mine, real} = both(p, [], "aabc", [{:capture, :all, :index}])
        assert mine == real, p
      end
    end

    defp refused?(p) do
      Rx.check(p, []) != :ok
    catch
      _, _ -> true
    end

    # The generator of step 63 with what found the cases above: classes
    # by name next to ranges, empty alternatives, counts with two bounds
    # on groups, references anywhere, caseless with ucp.
    @atoms ["a", "b", "A", "B", "_", " ", "1", ".", "\\d", "\\w", "\\s", "\\W", "[ab]", "[^a]"] ++
             ["[a-c1]", "[\\d_]", "[[:alpha:]]", "[[:upper:]]", "[[:lower:]]", "[^[:upper:]]"] ++
             ["[[:lower:]A]", "[[:upper:]-]", "[\\d-z]", "[[:alpha:]-z]", "[\\w-]", "[a-]", "-"] ++
             ["", "", "()", "\\1", "\\2", "[[:digit:][:upper:]]", "[[:punct:]]", "[[:xdigit:]]"]

    @counts ["", "*", "+", "?", "*?", "+?", "??", "{2}", "{1,2}", "{0,2}", "{0,3}", "{1,3}?"] ++
              ["{2,4}", "{0,}", "{1,}?", "{0,2}?"]

    defp pattern(0), do: Enum.random(@atoms)

    defp pattern(d) do
      case :rand.uniform(12) do
        x when x <= 3 -> pattern(0)
        4 -> pattern(d - 1) <> pattern(d - 1)
        5 -> pattern(d - 1) <> pattern(d - 1) <> pattern(d - 1)
        6 -> pattern(d - 1) <> "|" <> pattern(d - 1)
        7 -> "(" <> pattern(d - 1) <> "|)" <> Enum.random(@counts)
        8 -> "(" <> pattern(d - 1) <> ")" <> Enum.random(@counts)
        9 -> "(?:" <> pattern(d - 1) <> ")" <> Enum.random(@counts)
        10 -> pattern(0) <> Enum.random(@counts)
        11 -> Enum.random(["^", "$", "\\b", "(?=", "(?!"]) |> close(d)
        12 -> "(" <> pattern(d - 1) <> ")" <> pattern(0) <> "\\1"
      end
    end

    defp close("(?" <> _ = open, d), do: open <> pattern(d - 1) <> ")"
    defp close(assertion, _d), do: assertion

    @compile_opts [[], [:caseless], [:caseless, :unicode, :ucp], [:unicode, :ucp]] ++
                    [[:caseless, :multiline], [:dotall]]
    @run_opts [[], [:global], [{:capture, :all, :index}], [:global, {:capture, :all, :binary}]] ++
                [[{:capture, :all_but_first, :index}], [:global, {:capture, :all, :index}]]

    # The matcher follows PCRE2 (OTP 28). On OTP 27 this wider set finds
    # one more difference, in what `global` does after an empty match
    # (`\\b|\\s` on "bAB_a ": OTP 27 stops after the second empty match,
    # OTP 28 and the model go on to the space): not followed, and said
    # so in docs/STEP41.md. Step 63's own generator runs on both.
    @tag skip: System.otp_release() < "28"
    test "the matcher gives what :re.run/3 gives, on a wider set of generated patterns" do
      n = String.to_integer(System.get_env("GLA_FUZZ_REGEX") || "20000") * 2
      seed = String.to_integer(System.get_env("GLA_FUZZ_SEED") || "1")
      :rand.seed(:exsss, {seed, 7, 3})

      results =
        for _ <- 1..n do
          p = pattern(:rand.uniform(3))
          s = for _ <- 1..(:rand.uniform(7) - 1)//1, into: "", do: <<Enum.random(~c"aabbAB_ 1-")>>
          compile = Enum.random(@compile_opts)
          run = Enum.random(@run_opts)

          case :re.compile(p, compile) do
            {:error, _} ->
              # (what PCRE refuses, the matcher does not take)
              if refused?(p), do: :invalid, else: {:accepted, p}

            {:ok, _} ->
              {mine, real} = both(p, compile, s, run)

              cond do
                mine == :unsupported -> :unsupported
                mine == real -> :same
                true -> {:different, p, s, compile, run, real, mine}
              end
          end
        end

      assert Enum.filter(results, &is_tuple/1) == []
      # (the comparison is not empty)
      assert Enum.count(results, &(&1 == :same)) > n * 0.6
    end
  end
end
