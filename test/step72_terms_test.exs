defmodule GlaPlus.Step72TermsTest do
  @moduledoc """
  Review round 11 (BUGS_FABLE section F, D6, D9, D10; BUGS_ASTRA 4):
  terms and sequential code where the model passed with a value the BEAM
  does not give. Each case was run on the BEAM first; each one here is
  compared with it, or has to stop as unsupported where the model does
  not know the answer.

    * the `exception/1` of `defexception`: the struct with its defaults, a
      message or a keyword list of fields put into it;
    * two atoms whose names differ by a newline and a space;
    * closures made by the same `fn`, and `&name/arity`, are equal;
    * `node/1` of what has no node, `is_function/2` with a bad arity;
    * functions of `:lists` and `:maps` given what is no function, what is
      no boolean, an improper list;
    * `==` of an integer and a float inside a tuple, a list, a map;
    * `inspect/1`: keys that need quotes, DEL, `\#{`, bytes that are no text;
    * `receive ... after` with a time that is no timeout;
    * ETS: `last/1` of a set, options given twice, map and `[a | rest]`
      patterns, `'$0'`, a variable the head does not bind, `select/3`;
    * the options of `:atomics.new/2` and `:counters.new/2`; `spawn/1` of a
      function that takes an argument;
    * an observation that holds the atom `:">>"`.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Fuzz

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  @helpers ~S'''
    def v(x), do: Process.get(:no_such_key, x)
    defp mk, do: fn -> 1 end
    def mk2, do: {mk(), mk()}
    def loc(x), do: x
    def gnode(x) when node(x) == :nonode@nohost, do: :local
    def gnode(_), do: :no
    defmodule MyErr do
      defexception [:a, message: "dflt"]
    end
  '''

  defp compare(sources, opts \\ []) do
    sources
    |> Enum.map(&("isolated(fn -> " <> &1 <> " end)"))
    |> Fuzz.Proc.compare([helpers: @helpers] ++ opts)
  end

  defp same(sources), do: assert(compare(sources) == Enum.map(sources, fn _ -> :same end))

  defp stops(source, text) do
    assert [{:unsupported, reason}] = compare([source])
    assert reason =~ text
  end

  @tag :full
  test "exception/1 of defexception: defaults, a message, fields" do
    same([
      ~S|try do raise ArgumentError rescue e -> e.message end|,
      ~S|try do raise ArgumentError, message: "m" rescue e -> e.message end|,
      ~S|try do raise RuntimeError rescue e -> e.message end|,
      ~S|try do Map.fetch!(v(%{a: 1}), :b) rescue e in KeyError -> {e.key, e.term} end|,
      ~S|try do Map.update!(v(%{a: 1}), :b, & &1) rescue e -> e.term end|,
      ~S|try do Map.get_and_update!(v(%{a: 1}), :b, &{&1, &1}) rescue e -> e.term end|,
      ~S|try do :erlang.raise(:error, {:badkey, :b}, [{:maps, :get, [:b, %{a: 1}], []}]) rescue e -> e.term end|,
      ~S|try do Map.replace!(v(%{a: 1}), :b, 2) rescue e -> e.term end|,
      ~S|try do Map.fetch!(v(%{}), :b) catch :error, reason -> reason end|,
      ~S|try do :erlang.error({:badkey, :b}) rescue e -> e.term end|,
      ~S|try do Keyword.fetch!(v([a: 1]), :b) rescue e in KeyError -> {e.key, e.term} end|,
      ~S|try do Enum.max(v([])) rescue e -> e.message end|,
      ~S|try do Enum.reduce(v([]), fn a, b -> a + b end) rescue e -> e.message end|,
      ~S|try do raise KeyError, key: :k, term: %{} rescue e -> {e.key, e.term} end|,
      ~S|try do raise MyErr, a: 3 rescue e -> {e.a, e.message} end|,
      ~S|try do ArgumentError.exception(v([foo: 1])) rescue e -> {e.__struct__, e.key} end|,
      ~S|try do ArgumentError.exception(v(:x)) rescue e -> e.__struct__ end|,
      ~S|try do BadMapError.exception(v("m")) rescue e -> e.__struct__ end|
    ])
  end

  @tag :full
  test "raise/1 of a value in a variable: a string, an exception; a module stops the check" do
    same([
      ~S|try do raise v(%RuntimeError{message: "q"}) rescue e -> {e.__struct__, e.message} end|,
      ~S|try do raise v("str") rescue e -> {e.__struct__, e.message} end|
    ])

    stops(~S|try do raise v(ArgumentError) rescue e -> e.message end|, "raise/1")
    stops(~S|try do raise v(7) rescue e -> e.message end|, "raise/1")
  end

  @tag :full
  test "atoms whose names differ by a newline and a space are two atoms" do
    same([
      ~S|v(:"a\nb") == v(:"a b")|,
      ~S|{v(:"a\nb") < v(:"a b"), inspect(v(:"a\nb")), String.to_existing_atom(v("a\nb"))}|,
      ~S|map_size(Map.put(v(%{:"p\nq" => 1}), v(:"p q"), 2))|,
      ~S|{Atom.to_string(v(:"x y")), Atom.to_string(v(:"x\ny")), Atom.to_string(v(:"t\tu"))}|
    ])
  end

  test "closures of the same fn are equal when what they captured is" do
    same([
      ~S|{a, b} = mk2(); a == b|,
      ~S|(&loc/1) == (&loc/1)|,
      ~S|{f, g} = mk2(); m = %{f => 1}; {Map.get(m, g), map_size(Map.put(m, g, 2))}|,
      ~S|{a, _} = mk2(); h = &loc/1; l = List.delete([h, a], &loc/1); {length(l), hd(l) == a}|,
      ~S|fs = for i <- [1, 1, 2], do: fn -> i end; [a, b, c] = fs; {a == b, a == c, c.()}|,
      ~S|{(fn -> 1 end) == (fn -> 1 end), (fn x -> x end) == (fn x -> x end)}|
    ])
  end

  @tag :full
  test "to_existing_atom of a name the scenario does not contain stops the check" do
    same([~S|String.to_existing_atom(v("ok"))|])
    stops(~S|String.to_existing_atom(v("erts_internal"))|, "to_existing_atom")
    stops(~S|:erlang.list_to_existing_atom(v(~c"erts_internal"))|, "to_existing_atom")
  end

  @tag :full
  test "String.trim of text that is not ASCII stops the check" do
    same([
      ~S|{String.trim(v("  a b \n")), String.trim_leading(v(" a ")), String.trim_trailing(v(" a "))}|
    ])

    stops(~S|String.trim(v(<<0xC2, 0xA0, ?a, 0xE2, 0x80, 0x83>>))|, "String function")
    stops(~S|String.trim_leading(v(<<0xC2, 0xA0, ?a>>))|, "String function")
  end

  @tag :full
  test "node/1, is_function/2, atom_to_binary/2, erlang:raise/3" do
    same([
      ~S|{gnode(v(:a)), gnode(self()), gnode(make_ref())}|,
      ~S|try do node(v(:a)) rescue e -> e.__struct__ end|,
      ~S|try do is_function(v(fn -> 1 end), v(-1)) rescue e -> e.__struct__ end|,
      ~S|try do is_function(v(1), v(:a)) rescue e -> e.__struct__ end|,
      ~S|{is_function(v(fn -> 1 end), 0), is_function(v(fn -> 1 end), 1), is_function(v(1), 0)}|,
      ~S|{:erlang.atom_to_binary(v(:abc), :latin1), :erlang.binary_to_atom(v("ok"), :latin1), :erlang.atom_to_binary(v(:é), :utf8)}|,
      ~S|try do :erlang.raise(v(:error), :val, []) rescue e -> e.original end|,
      ~S|try do :erlang.error({:badkey, :k, v(%{a: 1})}) rescue e -> {e.key, e.term} end|
    ])

    stops(~S|:erlang.atom_to_binary(v(:é), :latin1)|, "String function")
    same([~S|try do :erlang.raise(v(:foo), :val, []) catch _, x -> x end|])

    stops(
      ~S|try do :erlang.error({:badarg, v(:x)}) rescue e -> e.message end|,
      "rescue of an error"
    )
  end

  @tag :full
  test "functions of lists and maps: no function, no boolean, an improper list" do
    same([
      ~S|try do :lists.filter(fn x -> x end, v([1])) rescue e -> e.original end|,
      ~S|try do :maps.filter(fn _, x -> x end, v(%{a: 1, b: nil})) rescue e -> e.__struct__ end|,
      ~S|try do Enum.map(v([]), v(:a)) rescue e -> e.__struct__ end|,
      ~S|try do Enum.reduce(v([]), 0, v(:nofun)) rescue e -> e.__struct__ end|,
      ~S|try do Enum.each(v([]), v(:nofun)) rescue e -> e.__struct__ end|,
      ~S|try do :lists.map(v(:nofun), v([])) rescue e -> e.__struct__ end|,
      ~S|try do :lists.foldl(v(:nofun), 0, v([])) rescue e -> e.__struct__ end|,
      ~S|try do :lists.filter(v(:nofun), v([])) rescue e -> e.__struct__ end|,
      ~S|try do :maps.fold(v(:nofun), 0, v(%{})) rescue e -> e.__struct__ end|,
      ~S|try do :maps.merge_with(v(:nofun), v(%{}), v(%{})) rescue e -> e.__struct__ end|,
      ~S|{:lists.filter(fn x -> x > 1 end, v([1, 2, 3])), :maps.filter(fn _, x -> x > 1 end, v(%{a: 1, b: 2})), Enum.map(v([1]), fn x -> x + 1 end)}|,
      ~S'[h | t] = :lists.reverse(v([1, 2]), v(:x)); {h, t}',
      ~S|{:lists.reverse(v([1, 2]), v([3])), :lists.reverse(v([]), v(:x)), :lists.member(v(3), v([1, 3])), :lists.keyfind(v(:z), 1, v([{:a}]))}|,
      ~S'{:lists.member(v(1), v([1 | 2])), :lists.keyfind(v(:a), 1, v([{:a} | :b]))}',
      ~S'try do :lists.member(v(9), v([1 | 2])) rescue e -> e.__struct__ end',
      ~S'try do :lists.reverse(v([1, 2 | 3])) rescue e -> e.__struct__ end',
      ~S|try do :lists.sort(v(:a)) rescue e -> e.__struct__ end|,
      ~S|try do :lists.duplicate(v(-1), :a) rescue e -> e.__struct__ end|,
      ~S|try do :lists.keydelete(:a, 1, v(:x)) rescue e -> e.__struct__ end|,
      ~S|try do :sets.add_element(1, v(:noset)) rescue e -> e.__struct__ end|
    ])

    stops(~S|try do :lists.map(fn x -> x end, v(:a)) rescue e -> e end|, "function of lists")
  end

  test "an integer and a float of the same value are == wherever they are" do
    sources =
      Enum.map(
        [
          ~S|{v({1}) == v({1.0}), v([1, 2]) == v([1.0, 2.0]), v(%{a: 1}) == v(%{a: 1.0}), v(%{1 => :a}) == v(%{1.0 => :a})}|,
          ~S|{v(1) == v(1.0), v(1) === v(1.0), v({1}) === v({1.0}), v({1, [2.5]}) != v({1.0, [2.5]})}|,
          ~S|{:lists.keyfind(v(1.0), 1, v([{1, :x}])), :lists.keymember(v(1.0), 1, v([{1, :x}])), List.keyfind(v([{1, :x}]), 1.0, 0), :lists.keydelete(v(1.0), 1, v([{1, :x}]))}|,
          ~S|Enum.sort(v([{1.0, :b}, {1, :a}]))|,
          ~S|{:lists.member(v(1.0), v([1])), max(v(1), v(1.0)), v({1.5}) < v({2}), v([1.0]) -- v([1])}|
        ],
        &("isolated(fn -> " <> &1 <> " end)")
      )

    result =
      Fuzz.compare(sources,
        helpers: Fuzz.Proc.helpers() <> @helpers,
        scenario: %{allow_crash: true, clock: :quiet, floats: :fractions},
        bounds: %{max_spawns: 6, max_mailbox: 6, max_timer_fires: 0}
      )

    assert result == Enum.map(sources, fn _ -> :same end)
  end

  test "-0.0 and inspect of a float stop the check" do
    for source <- [~S|v(0.0) === v(-0.0)|, ~S|inspect(v(1.5))|] do
      assert [{:unsupported, _}] =
               Fuzz.compare(["isolated(fn -> " <> source <> " end)"],
                 helpers: Fuzz.Proc.helpers() <> @helpers,
                 scenario: %{allow_crash: true, clock: :quiet, floats: :fractions},
                 bounds: %{max_spawns: 3, max_timer_fires: 0}
               )
    end
  end

  @tag :full
  test "inspect: quoted keys, DEL, an interpolation, bytes that are no text; options" do
    same([
      ~S|inspect(v("a\#{b"))|,
      ~S|inspect(v([{:"foo bar", 1}]))|,
      ~S|inspect(v(%{:"foo bar" => 1}))|,
      ~S|inspect(v([127]))|,
      ~S|{inspect(v("\d")), inspect(v(<<1, 2>>)), inspect(v("a\n")), inspect(v([7, 127])), inspect(v([a: 1, "b c": 2]))}|,
      ~S|{inspect(v([a: 1])), inspect(v({:ok, ~c"hi", nil})), inspect(v(:"Elixir.Foo")), inspect(v([{nil, 1}, {Foo, 2}]))}|,
      ~S|inspect(v([1, 2]), limit: :infinity)|
    ])

    stops(~S|inspect(v(<<255>>))|, "inspect of")
    stops(~S"inspect(v([1 | 2]))", "inspect of")
    stops(~S|inspect(v(255), base: :hex)|, "inspect/2 with options")
    stops(~S|inspect(v([1, 2, 3, 4]), limit: 2)|, "inspect/2 with options")
  end

  @tag :full
  test "receive after a time that is no timeout is the error timeout_value" do
    same([
      ~S|x = v(-1); try do receive do :m -> :m after x -> :t end rescue e -> e.original end|,
      ~S|x = v(:soon); try do receive do :m -> :m after x -> :t end rescue e -> e.original end|,
      ~S|x = v(:infinity); send(self(), :m); receive do :m -> :m after x -> :t end|,
      ~S|x = v(-1); send(self(), :m); receive do :m -> :got after x -> :t end|,
      ~S|x = v(0); receive do :m -> :got after x -> :t end|
    ])
  end

  @tag :full
  test "ETS: last/1 of a set, options given twice, options the BEAM refuses" do
    same([
      ~S|t = :ets.new(:t, [:set]); :ets.insert(t, [{1, :a}, {2, :b}]); :ets.first(t) == :ets.last(t)|,
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{1, :a}, {2, :b}]); {:ets.first(t), :ets.last(t)}|,
      ~S|t = :ets.new(:t, [:ordered_set, :duplicate_bag]); :ets.info(t, :type)|,
      ~S|t = :ets.new(:t, [:bag, :set, :public]); {:ets.info(t, :type), :ets.info(t, :protection)}|,
      ~S|t = :ets.new(:t, [:public, :private]); :ets.info(t, :protection)|,
      ~S|t = :ets.new(:t, [:private, :protected]); :ets.info(t, :protection)|,
      ~S|t = :ets.new(:t, [{:keypos, 2}, {:keypos, 1}]); :ets.info(t, :keypos)|,
      ~S|try do :ets.new(:t, v([:bogus])) rescue e -> e.__struct__ end|,
      ~S|try do :ets.new(:t, v([{:keypos, 0}])) rescue e -> e.__struct__ end|
    ])
  end

  @tag :full
  test "ETS match specifications: maps, [a | rest], '$0', unbound variables, select/3" do
    same([
      ~S|t = :ets.new(:t, [:set]); :ets.insert(t, {1, %{k: 1, j: 2}}); {:ets.match(t, {:"$1", %{k: 1}}), :ets.match(t, {:_, %{k: :"$1"}}), :ets.match_object(t, {:_, %{}}), :ets.match(t, {:"$1", %{k: 2}})}|,
      ~S|t = :ets.new(:t, [:set]); :ets.insert(t, {1, 7}); :ets.select(t, [{{:"$1", :"$2"}, [], [%{a: :"$2"}]}])|,
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{1, :a}, {2, :b}]); :ets.select(t, [{{:"$1", :_}, [], [%{:"$1" => :"$1"}]}])|,
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{1, :a}, {2, :b}]); {:ets.match(t, {:"$0", :"$1"}), :ets.select(t, [{{:"$0", :"$1"}, [{:>, :"$0", 1}], [{{:"$1", :"$0"}}]}]), :ets.select(t, [{{:"$1", :"$2"}, [{:==, :"$2", :b}], [:"$$"]}])}|,
      ~S't = :ets.new(:t, [:set]); :ets.insert(t, {1, [:a, :b]}); {:ets.match_object(t, {:_, [:a | :_]}), :ets.match(t, {:_, [:a | :"$1"]}), :ets.match(t, {:_, [:b | :"$1"]})}',
      ~S|t = :ets.new(:t, [:set]); :ets.insert(t, {1, 2}); try do :ets.select(t, [{{:"$1", :_}, [{:>, :"$2", 0}], [:"$1"]}]) rescue e -> e.__struct__ end|,
      ~S|t = :ets.new(:t, [:set]); try do :ets.select(t, [{{:"$1", :_}, [], [:"$2"]}]) rescue e -> e.__struct__ end|,
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.insert(t, [{1, :a}, {2, :b}, {3, :c}]); {l1, c1} = :ets.select(t, [{{:"$1", :_}, [], [:"$1"]}], 2); {l2, c2} = :ets.select(c1); {l1, l2, :ets.select(c2)}|,
      ~S|t = :ets.new(:t, [:ordered_set]); try do :ets.select(t, [{{:"$1", :_}, [], [:"$1"]}], 0) rescue e -> e.__struct__ end|,
      ~S|t = :ets.new(:t, [:ordered_set]); :ets.select(t, [{{:"$1", :_}, [], [:"$1"]}], 1)|
    ])
  end

  @tag :full
  test "atomics and counters: options; spawn of a function that takes an argument" do
    same([
      ~S|try do :atomics.new(1, v([:bogus])) rescue e -> e.__struct__ end|,
      ~S|try do :counters.new(1, v([:bogus])) rescue e -> e.__struct__ end|,
      ~S|a = :atomics.new(1, signed: true); :atomics.sub_get(a, 1, 1)|,
      ~S|c = :counters.new(1, [:write_concurrency]); :counters.add(c, 1, 2); :counters.get(c, 1)|,
      ~S|try do spawn_monitor(v(fn _ -> :ok end)) rescue e -> e.__struct__ end|,
      ~S|pid = spawn(v(fn _ -> :ok end)); is_pid(pid)|,
      ~S|Process.flag(:trap_exit, true); pid = spawn_link(v(fn _ -> :ok end)); receive do {:EXIT, ^pid, {{:badarity, _}, _}} -> :badarity end|
    ])

    stops(~S|:atomics.new(1, signed: false)|, "signed: false")
  end

  @tag :full
  test "an observation with atoms and strings that look like TLA+ brackets" do
    same([
      ~S|v(:">>")|,
      ~S'{v(:">>"), v(:"<<"), v(:"\\"), v(:"a\"b"), v("x>>y"), v(:"}"), v(:"]"), v(:"|->")}'
    ])

    Code.put_compiler_option(:ignore_module_conflict, true)

    path = Path.join([GlaPlus.TLC.work_dir(), "fuzz", "step72_brackets.ex"])
    File.mkdir_p!(Path.dirname(path))

    File.write!(path, """
    defmodule GlaPlus.Step72Brackets do
      def run, do: :">>"
    end
    """)

    GlaPlus.Loader.compile_file(path)

    r =
      GlaPlus.Check.run(%{
        name: "step72_brackets",
        files: [path],
        clients: [c1: {GlaPlus.Step72Brackets, :run, []}],
        checks: [:one_outcome]
      })

    assert r.kind == :pass
  end
end
