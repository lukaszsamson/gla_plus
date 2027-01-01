defmodule GlaPlus.Step224InnerStubsTest do
  @moduledoc """
  A stub of a function that the library calls inside another one, and a
  library module given in `ebin:`: the operators of the compiler must not
  hide them.
  """
  use ExUnit.Case, async: false
  alias Fix.InnerStubs
  alias GlaPlus.Check

  @moduletag :tlc
  @fixture "test/fixtures/inner_stubs.ex"

  defp run(fun, more) do
    Check.run(
      Map.merge(
        %{
          name: "inner_stubs_#{fun}",
          files: [@fixture],
          clients: [c1: {InnerStubs, fun, []}],
          observe: {InnerStubs, :result},
          keep_alive: [:c1],
          bounds: %{max_spawns: 2, max_stack: 60, max_int: 200}
        },
        Map.new(more)
      )
    )
  end

  defp stub({m, f, a}, to), do: [stubs: %{{m, f, a} => {InnerStubs, to}}]

  defp used({m, f, a}, to),
    do:
      "#{inspect(m)}.#{f}/#{a} is replaced by the scenario's stub #{inspect(InnerStubs)}.#{to}/#{a}"

  # the value, and that the stub is in the assumptions
  for {fun, mfa, to, ends} <- [
        {:sort, {:lists, :sort, 1}, :same, [[2, 1]]},
        {:sort_captured, {:lists, :sort, 1}, :same, [[[2, 1]]]},
        {:sort_computed, {:lists, :sort, 1}, :same, [[2, 1]]},
        {:in_list, {:lists, :member, 2}, :no_member, [false]},
        {:turned, {:lists, :reverse, 2}, :same, [[2, 1]]},
        {:fold, {:maps, :next, 1}, :none, [[]]},
        {:trimmed, {String.Break, :trim_leading, 1}, :told, [{:told, " a"}]},
        {:each, {Enum, :each, 2}, :nothing, [:none]},
        {:inform, {:erlang, :process_info, 2}, :info, [{:registered_name, :stubbed}]},
        {:call_computed, {InnerStubs, :ask, 1}, :told, [{:told, 1}]},
        {:called, {InnerStubs.Server, :init, 1}, :init, [:from_stub]},
        # a stub with a step, in a function that had none
        {:sort, {:lists, :sort, 1}, :steps, [[2, 1], :other]}
      ] do
    if {fun, to} != {:sort, :same}, do: @tag(:full)

    test "#{fun} with #{inspect(mfa)} replaced by #{to}" do
      mfa = unquote(Macro.escape(mfa))
      r = run(unquote(fun), stub(mfa, unquote(to)))
      assert r.kind == :pass and r.exhaustive, Check.format(r)

      assert Enum.sort(r.terminals) ==
               unquote(Macro.escape(Enum.sort(for e <- ends, do: {:ok, e})))

      assert used(mfa, unquote(to)) in r.assumptions
    end
  end

  # what the model has of its own, and cannot translate
  @tag :full
  test "a stub inside a part of the model stops the check, or is named" do
    r = run(:match, stub({:re, :run, 3}, :no_match))
    assert r.kind == :unsupported or r.terminals == [{:ok, nil}], Check.format(r)

    r = run(:called, stub({:erlang, :monitor, 2}, :seven))
    assert r.kind == :pass and r.terminals == [{:ok, 1}], Check.format(r)

    assert Enum.any?(
             r.assumptions,
             &(&1 =~ "the stub of :erlang.monitor/2 is not used inside GenServer.call/2")
           )
  end

  test "a stub that replaces nothing is named in the result" do
    r = run(:set, stub({:lists, :max, 1}, :zero))
    assert r.kind == :pass and r.terminals == [{:ok, MapSet.new([1, 2])}], Check.format(r)

    assert Enum.any?(
             r.assumptions,
             &(&1 =~ "stubs that replace nothing" and &1 =~ ":lists.max/1")
           )
  end

  defp lines(r, mfa),
    do: r |> Check.format() |> String.split("\n") |> Enum.filter(&(&1 =~ "the stub of " <> mfa))

  test "the text of a pass names a stub that replaces nothing" do
    r = run(:set, stub({:lists, :max, 1}, :zero))
    assert r.kind == :pass, Check.format(r)

    assert lines(r, ":lists.max/1") ==
             ["  the stub of :lists.max/1 replaces nothing: no translated code calls it"]
  end

  @tag :full
  test "the text of a counterexample names a stub that replaces nothing" do
    r = run(:set, [finally: [{InnerStubs, :never}]] ++ stub({:lists, :max, 1}, :zero))
    assert r.kind == :counterexample, Check.format(r)
    assert [_] = lines(r, ":lists.max/1")
  end

  @tag :full
  test "the text names a stub that a part of the model does not use" do
    for {more, kind} <- [{[], :pass}, {[finally: [{InnerStubs, :never}]], :counterexample}] do
      r = run(:called, more ++ stub({:erlang, :monitor, 2}, :seven))
      assert r.kind == kind, Check.format(r)
      assert [line] = lines(r, ":erlang.monitor/2")
      assert line =~ ~r"^  the stub of :erlang.monitor/2 is not used inside .*GenServer.call/2"
    end
  end

  test "the text has no line for a stub that is used" do
    r = run(:sort, stub({:lists, :sort, 1}, :same))
    assert r.kind == :pass, Check.format(r)
    refute Check.format(r) =~ "the stub of"
  end

  # The modules are compiled to files and not loaded: they would replace
  # the library of this VM.
  defp ebin(name, source) do
    dir = Path.join(System.tmp_dir!(), "gla_ebin_#{name}_#{System.pid()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    file = Path.join(dir, "#{name}.ex")
    File.write!(file, source)

    {out, code} =
      System.cmd("elixirc", ["--ignore-module-conflict", "-o", dir, file], stderr_to_stdout: true)

    assert code == 0, out
    [ebin: [dir]]
  end

  @tag :full
  test "a module of ebin: runs, and not the operators for the installed one" do
    given =
      ebin("string", """
      defmodule String do
        def length(_), do: :mine
        def upcase(s), do: {:mine, s}
        def mine, do: :only_here
      end
      """)

    for {fun, expected} <- [length_of: :mine, both: {:mine, {:mine, "abc"}, :only_here}] do
      r = run(fun, given)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [{:ok, expected}]
    end
  end

  # (Enum.sum/1 and MapSet.new/1 reach a module of ebin: from the installed
  # code; :lists.reverse/2 is a BIF, which a module cannot replace)
  @tag :full
  test "... also where the library calls it" do
    given = ebin("lists", "defmodule :lists do\n  def sort(l), do: {:mine, l}\nend")
    r = run(:sort, given)
    assert r.kind == :pass and r.terminals == [{:ok, {:mine, [2, 1]}}], Check.format(r)
  end

  @tag :full
  test "another version of a part of the model is refused" do
    r = run(:started, ebin("server", "defmodule GenServer do\n  def start(_, _), do: :mine\nend"))
    assert r.kind == :unsupported and r.reason =~ "GenServer", Check.format(r)

    r = run(:groups, ebin("pg", "defmodule :pg do\n  def which_groups, do: :mine\nend"))
    assert r.kind == :unsupported and r.reason =~ ":pg in the scenario's ebin:", Check.format(r)
  end

  # the reader of :pg that cannot tell an order, when it can
  @tag :full
  test "a MapSet of ebin: that sees the order of a group gets every order" do
    given =
      ebin(
        "mapset",
        "defmodule MapSet do\n  def new(l), do: hd(l)\n  def member?(a, b), do: a == b\nend"
      )

    for order <- [nil, "eager"] do
      if order, do: System.put_env("GLA_PG_ORDER", order)

      try do
        r =
          Check.run(
            Map.merge(
              %{
                name: "inner_stubs_pg",
                files: ["test/fixtures/pg_readers.ex"],
                clients: [alice: {Fix.PgReaderStub, :read, [:set]}],
                observe: {Fix.PgReaderStub, :result},
                keep_alive: [:alice]
              },
              Map.new(given)
            )
          )

        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert r.terminals == [{:ok, false}]
      after
        System.delete_env("GLA_PG_ORDER")
      end
    end
  end
end
