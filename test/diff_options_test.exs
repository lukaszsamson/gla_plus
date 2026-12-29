defmodule GlaPlus.DiffOptionsTest do
  use ExUnit.Case, async: false

  alias GlaPlus.Diff.Options
  alias Mix.Tasks.Gla.Diff

  setup do
    shell = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(shell) end)
  end

  test "each target generates a default, invalid elements and both orders" do
    for target <- Options.targets() do
      cases = Options.cases(target)
      assert {[], 1} in cases
      assert Enum.map(cases, &elem(&1, 1)) == Enum.to_list(1..length(cases))
      lists = Enum.map(cases, &elem(&1, 0))
      assert lists == Enum.uniq(lists)
      assert [1] in lists
      assert Enum.any?(lists, &match?([x, x], &1))

      assert Enum.any?(lists, fn
               [a, b] when a != b -> [b, a] in lists
               _ -> false
             end)
    end
  end

  test "targets are fixed and a scenario never silently becomes an option sweep" do
    assert :ok = Diff.run(~w(--options list))
    assert_received {:mix_shell, :info, [out]}
    assert out =~ ":counters.new"

    for args <- [
          ~w(--options unknown),
          ~w(--options all --case 1),
          ~w(--case 1 path.exs),
          ~w(--options :ets.new --case 900),
          ~w(--options :ets.new --case 0),
          ~w(--options :ets.new path.exs),
          ~w(--options :ets.new --trials 2)
        ] do
      assert catch_exit(Diff.run(args)) == {:shutdown, 3}
    end
  end

  @tag :full
  @tag :tlc
  test "the BEAM and the model agree for counters, including errors" do
    assert :ok = Diff.run(~w(--options :counters.new))
    assert_received {:mix_shell, :info, ["9 matched, 0 different, 0 incomplete"]}
  end

  @tag :full
  @tag :tlc
  test "a kernel that accepts duplicate counter backends disagrees on the selected case" do
    check =
      ~S|Len(g2[2].l) # 1 \/ g2[2].l[i] \notin {TAtom("write_concurrency"), TAtom("atomics")}|

    change = {String.replace(check, "# 1", "< 1"), check}

    GlaPlus.Fuzz.Race.with_kernel(change, fn ->
      assert catch_exit(Diff.run(~w(--options :counters.new --case 4))) == {:shutdown, 1}
      assert_received {:mix_shell, :error, [out]}
      assert out =~ "DIFFERENT :counters.new --case 4 [:atomics, :atomics]"
      assert out =~ "BEAM {:error, :badarg}"
      assert out =~ "Model [0]"
      assert_received {:mix_shell, :info, ["0 matched, 1 different, 0 incomplete"]}
    end)
  end

  @tag :full
  @tag :tlc
  @tag :tmp_dir
  test "a missing case in a finished search stays a difference", %{tmp_dir: dir} do
    file = Path.join(dir, "missing.ex")

    File.write!(file, """
    defmodule Fix.MissingOption do
      def run, do: {1, probe(1)}
      def probe(_), do: :same_value
    end
    """)

    s =
      GlaPlus.Scenario.new(%{
        name: "missing_option",
        files: [file],
        clients: [client: {Fix.MissingOption, :run, []}]
      })

    assert {:ok, [:same, {:different, :same_value, []}]} =
             GlaPlus.Diff.run_cases(s, [1, 2], 5000)
  end

  @tag :full
  @tag :tlc
  test "an unsupported option is not a match" do
    assert catch_exit(Diff.run(~w(--options :atomics.new --case 3))) == {:shutdown, 2}
    assert_received {:mix_shell, :error, [out]}
    assert out =~ "INCOMPLETE :atomics.new --case 3 [signed: false]"
    assert out =~ "UNSUPPORTED"
  end
end
