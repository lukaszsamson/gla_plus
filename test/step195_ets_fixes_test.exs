defmodule GlaPlus.Step195EtsFixesTest do
  @moduledoc """
  Step 195, ETS and the term library: what uses a shared table (`:ets.info`,
  the creation of a named table, a use that fails), match specifications the
  BEAM refuses, `:ets.select/1` after a change of the table, a stored
  `:undefined` in the process dictionary, `:lists` functions with effects on
  something that is no list, and the sorting of keys. Each is compared with
  the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Fuzz, Loader}

  @moduletag :tlc
  @moduletag timeout: 300_000
  @file_ "test/fixtures/ets_fixes.ex"
  @fix Fix.EtsFixes

  setup_all do
    Loader.compile_file(@file_)
    :ok
  end

  defp check(fun, args) do
    Check.run(%{
      name: "ets_fixes_#{fun}",
      files: [@file_],
      clients: [alice: {@fix, fun, args}],
      checks: [:one_outcome],
      skip_generic: ["NoCrash"],
      shared_ets: true,
      bounds: %{max_spawns: 4}
    })
  end

  defp model(fun, args) do
    r = check(fun, args)
    assert is_list(r.terminals), Check.format(r)
    r.terminals |> Enum.map(fn %{alice: {:ok, v}} -> v end) |> Enum.uniq() |> Enum.sort()
  end

  defp beam(fun, args) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(@fix, fun, args)}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, value}} -> value
    after
      5_000 -> flunk("#{fun} did not end on the BEAM")
    end
  end

  # (these two have a process that only reads, after a wait of its own)
  defp waits(fun, n, reader) when fun in [:new_then_insert, :opened], do: [n, reader]
  defp waits(_fun, n, _reader), do: [n]

  # (counts: longer and shorter than it takes to start a process)
  @waits {0, 5_000, 50_000, 200_000}
  @reads {0, 1_000, 20_000, 100_000, 300_000, 800_000}

  # Runs until each of the outcomes was there; any other fails at once.
  defp all_on_beam(fun, outcomes) do
    Enum.reduce_while(1..20_000, MapSet.new(), fn i, seen ->
      seen =
        MapSet.put(
          seen,
          beam(fun, waits(fun, elem(@waits, rem(i, 4)), elem(@reads, rem(div(i, 4), 6))))
        )

      assert MapSet.subset?(seen, MapSet.new(outcomes))
      if MapSet.size(seen) == length(outcomes), do: {:halt, seen}, else: {:cont, seen}
    end)
    |> Enum.sort()
  end

  for {fun, outcomes} <- [
        limiter: [[:full, true], [true, true]],
        create_unless: [[:gla_fix_tab, :taken], [:gla_fix_tab, :there]],
        new_then_insert: [0, 1, :undefined],
        lookup_fails: [[:had, :won], [:won, :won]],
        lookup_fails_in: [[:had, :won], [:won, :won]],
        opened: [:private, [], [{1}]]
      ] do
    test "shared tables: every outcome of #{fun}" do
      assert model(unquote(fun), waits(unquote(fun), 0, 0)) == unquote(Macro.escape(outcomes))

      assert all_on_beam(unquote(fun), unquote(Macro.escape(outcomes))) ==
               unquote(Macro.escape(outcomes))
    end
  end

  test "asking until a named table is there has an end" do
    r = check(:poll, [])
    assert r.kind == :pass, Check.format(r)
    assert model(:poll, []) == [:there]
    assert beam(:poll, []) == :there
  end

  test "the size of a private table of another process stops the check" do
    r = check(:private_size, [])
    assert r.kind == :unsupported
    assert r.reason =~ "private table of another process"
  end

  test ":lists functions with effects take a list only" do
    calls =
      for which <- [:foreach, :foldl, :map],
          arg <- [%{1 => 2}, 1..2, :a, [], [1, 2]],
          do: {which, arg}

    args = [calls ++ [{:each, 1..2}]]
    assert model(:lists, args) == [beam(:lists, args)]
  end

  test "a pattern of many code points: the same parts, and code that does not double" do
    for string <- ["añ€😀efghijklmnop rest", "añ€😀efghijklmno"] do
      assert model(:points, [string]) == [beam(:points, [string])]
    end
  end

  @ms ~S|t = :ets.new(:t, []); :ets.insert(t, {1, 2}); e = :ets.new(:e, []); f = fn ms -> for x <- [t, e] do try do :ets.select(x, ms) rescue ArgumentError -> :badarg end end end; |

  test "match specifications the BEAM refuses" do
    exprs =
      for ms <- [
            ~S|[{{:"$1", :"$2"}, [], [{1, :"$2"}]}]|,
            ~S|[{{:"$1", :"$2"}, [], [{:ok, :"$2"}]}]|,
            ~S|[{{:"$1", :"$2"}, [], [[{:"$1", :"$2"}]]}]|,
            ~S|[{{:"$1", :"$2"}, [], [%{a: {1, 2}}]}]|,
            ~S|[{{:"$1", :"$2"}, [], [{{:"$1", {}}}]}]|,
            ~S|[{{:"$1", :"$2"}, [{1, 2}], [:"$1"]}]|,
            ~S|[{{:"$1", :"$2"}, [{:andalso, false, {1, 2}}], [:"$1"]}]|,
            ~S|[{{:"$1", :"$2"}, [{:is_atom, 1, 2}], [:"$1"]}]|,
            ~S|[{{:"$1", :"$2"}, [], [:"$1"]}, {{:"$1"}, [], [{1, 2}]}]|,
            ~S|[{{:"$1", %{:"$2" => 1}}, [], [:"$1"]}]|,
            ~S|[{{:"$1", %{:_ => 1}}, [], [:"$1"]}]|,
            # and some it takes
            ~S|[{{:"$1", %{{:"$2"} => 1}}, [], [:"$1"]}]|,
            ~S|[{{:"$1", :"$2"}, [], [{{1, :"$2"}}]}]|,
            ~S|[{{:"$1", :"$2"}, [], [{:const, {1, :"$3"}}]}]|,
            ~S|[{{:"$1", :"$2"}, [{:is_integer, :"$1"}, {:<, :"$1", :"$2"}], [{{}}]}]|
          ],
          do: @ms <> "f.(#{ms})"

    more = [
      ~S|t = :ets.new(:t, []); :ets.match_object(t, {%{:"$1" => 1}})|,
      ~S|t = :ets.new(:t, []); :ets.select_delete(t, [{{:"$1"}, [], [{1, 2}]}])|,
      ~S|t = :ets.new(:t, []); :ets.select(t, [{{:"$1"}, [], [{1, 2}]}], 1)|
    ]

    assert Fuzz.compare(exprs ++ more) == List.duplicate(:same, length(exprs ++ more))
  end

  test "a call that fails in the body of a match specification is :EXIT where it stands" do
    exprs =
      for body <- [
            ~S|{{:"$1", {:+, :"$1", :a}}}|,
            ~S|[{:hd, :"$1"}, 2]|,
            ~S|%{a: {:+, :"$1", :a}}|,
            ~S/[1 | {:+, :"$1", :a}]/,
            ~S|{:is_atom, {:+, :"$1", :a}}|,
            ~S|{:==, {:+, :"$1", :a}, :EXIT}|,
            ~S|{:not, {:+, :"$1", :a}}|,
            ~S|{:orelse, {:+, :"$1", :a}, true}|,
            ~S|{{1, {:orelse, 1, true}}}|,
            ~S|{:orelse, false, {:+, :"$1", :a}}|
          ],
          body = String.replace(body, "{:hd, :\"$1\"}", "{:-, :a, 1}"),
          do: @ms <> ~s|f.([{{:"$1", :_}, [], [#{body}]}])|

    guards =
      for guard <- [~S|{:is_atom, {:+, :"$1", :a}}|, ~S|{:orelse, {:+, :"$1", :a}, true}|],
          do: @ms <> ~s|f.([{{:"$1", :_}, [#{guard}], [1]}])|

    assert Fuzz.compare(exprs ++ guards) == List.duplicate(:same, length(exprs ++ guards))
  end

  @batches ~S|ms = [{{:"$1", :_}, [], [:"$1"]}]; go = fn type, change -> t = :ets.new(:t, [type]); :ets.insert(t, for(i <- 1..4, do: {2 * i, i})); {_, c} = :ets.select(t, ms, 2); change.(t); case :ets.select(c) do {l, :"$end_of_table"} -> {l, :end}; {l, c} -> {l, case(:ets.select(c), do: ({k, _} -> k; e -> e))}; e -> e end end; |

  test "select/1 of an ordered_set goes on after the last key, in the table as it is" do
    exprs =
      for change <- [
            ":ets.delete(t, 6)",
            ":ets.delete(t, 4)",
            ":ets.delete_all_objects(t)",
            ":ets.insert(t, [{0, 0}, {5, 1}, {9, 9}])",
            "t"
          ],
          do: @batches <> "go.(:ordered_set, fn t -> #{change} end)"

    all =
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{1, 1}, {2, 2}]); ms = [{{:"$1", :_}, [], [:"$1"]}]; {_, c} = :ets.select(t, ms, 2); :ets.insert(t, {3, 3}); :ets.select(c)|

    gone =
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{1, 1}, {2, 2}]); {_, c} = :ets.select(t, [{{:"$1", :_}, [], [:"$1"]}], 1); :ets.delete(t); :ets.select(c)|

    assert Fuzz.compare([all, gone | exprs]) == List.duplicate(:same, length(exprs) + 2)
  end

  test "select/1 of another table stops the check when rows to come have changed" do
    for type <- [:set, :duplicate_bag] do
      assert [{:unsupported, reason}] =
               Fuzz.compare([@batches <> "go.(:#{type}, fn t -> :ets.insert(t, {9, 9}) end)"])

      assert reason =~ "since the batch before"
    end

    # rows that were handed out may go, and rows the specification does not take may come
    same =
      ~S|ms = [{{:"$1", :a}, [], [:"$1"]}]; for type <- [:set, :bag], n <- [1, 2] do t = :ets.new(:t, [type]); :ets.insert(t, for(i <- 1..4, do: {i, :a})); {l, c} = :ets.select(t, ms, n); for i <- l, do: :ets.delete(t, i); :ets.insert(t, {9, :b}); {r, _} = :ets.select(c); {length(l), length(r), l -- r == l} end|

    assert Fuzz.compare([same]) == [:same]
  end

  test "the process dictionary: Process takes a stored :undefined for no value" do
    exprs = [
      ~S|:erlang.put(:k, :undefined); {Process.get(:k), Process.get(:k, 1), :erlang.get(:k), Process.get_keys()}|,
      ~S|:erlang.put(:k, :undefined); {Process.put(:k, 2), Process.put(:k, :undefined), Process.delete(:k), Process.get_keys()}|,
      ~S|Process.put(:k, :undefined); {:erlang.put(:k, 3), :erlang.put(:k, :undefined), :erlang.erase(:k)}|,
      ~S|Process.put(:k, nil); {Process.get(:k, 1), :erlang.get(:k), Process.delete(:k)}|
    ]

    assert Fuzz.compare(exprs) == List.duplicate(:same, length(exprs))
  end

  test "small differences of ETS and String.replace" do
    t = ~S|t = :ets.new(:t, []); :ets.insert(t, {:a, 1}); |

    exprs =
      [
        "f = fn d -> try do :ets.update_counter(t, :a, 1, d) rescue ArgumentError -> :badarg end end; {f.(0), f.({}), f.({:x, 1}), :ets.tab2list(t)}",
        "f = fn up -> try do :ets.update_element(t, :absent, up) rescue ArgumentError -> :badarg end end; {f.(:bad), f.({0, 1}), f.([:bad]), f.([])}",
        ":ets.update_element(t, :a, :bad)",
        ":ets.update_element(t, :a, [{2, 5}, :bad])",
        "f = fn o -> try do {:ets.setopts(t, o), :ets.info(t, :protection), :ets.info(t, :heir)} rescue ArgumentError -> :badarg end end; {f.({:protection, :public}), f.([{:protection, :private}, {:heir, :none}]), f.([{:protection, :public}, {:protection, :public}]), f.({:protection, :foo}), f.({:keypos, 1}), f.([])}",
        ~S|for x <- [1, "a", {1}, [], self(), make_ref()] do try do :ets.info(x) rescue ArgumentError -> :badarg end end|,
        ~S|for x <- [1, make_ref()] do try do :ets.info(x, :size) rescue ArgumentError -> :badarg end end|,
        ":ets.delete(t); {:ets.info(t), :ets.info(t, :size), :ets.info(:nope), :ets.info(:nope, :size)}"
      ]
      |> Enum.map(&(t <> &1))

    replace = [
      ~S|String.replace("abc", ~r/(b)/, fn a, b -> a <> b end)|,
      ~S|String.replace("abc", "b", fn a, b -> a <> b end)|,
      ~S|String.replace("abc", ~r/(b)/, fn a -> a <> a end)|
    ]

    assert Fuzz.compare(exprs ++ replace) == List.duplicate(:same, length(exprs ++ replace))
  end

  test "more keys than are sorted one by one: maps, and an ordered_set" do
    exprs = [
      ~S|m = Map.new(for(i <- 40..1//-1, do: {{rem(i * 7, 11), i, "k"}, i})); {Enum.sort(Map.keys(m)) == Enum.sort(for(i <- 1..40, do: {rem(i * 7, 11), i, "k"})), Enum.take(:maps.to_list(:maps.iterator(m, :ordered)), 5)}|,
      ~S|Process.put(:a, 1); keys = [3, :b, "x", {1}, [], [1], {0, 0}, %{}, :a, 2, "w"]; m = Map.new(keys, &{&1, 0}); Enum.map(:maps.to_list(:maps.iterator(m, :ordered)), &elem(&1, 0))|,
      ~S|t = :ets.new(:t, [:ordered_set]); for i <- 1..30, do: :ets.insert(t, {{rem(i * 7, 11), rem(i, 4)}, i}); :ets.insert(t, {1, :a}); :ets.tab2list(t)|
    ]

    assert Fuzz.compare(exprs) == List.duplicate(:same, length(exprs))
  end
end
