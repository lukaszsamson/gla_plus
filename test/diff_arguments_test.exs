defmodule GlaPlus.DiffArgumentsTest do
  use ExUnit.Case, async: false

  alias GlaPlus.Diff.Arguments
  alias Mix.Tasks.Gla.Diff

  setup do
    shell = Mix.shell()
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(shell) end)
  end

  test "vary one argument at a time, keeping a valid first case" do
    [{[1, {:a, :b}] = valid, _} | rows] = Arguments.probes(":erlang.element")

    assert Enum.all?(rows, fn {args, _} ->
             Enum.count(Enum.zip(valid, args), fn {a, b} -> a != b end) == 1
           end)

    assert Enum.any?(rows, &match?({[0, {:a, :b}], _}, &1))
    assert Enum.any?(rows, &match?({[1, []], _}, &1))
  end

  test "only one catalog can be selected and only known calls can run" do
    assert :ok = Diff.run(~w(--arguments list))
    assert_received {:mix_shell, :info, [out]}
    assert out =~ ":erlang.binary_part"
    assert out =~ ":ets.update_counter"

    for args <- [
          ~w(--arguments :unknown),
          ~w(--arguments all --case 1),
          ~w(--arguments :maps.find --case 999),
          ~w(--arguments list --options list),
          ~w(--arguments :maps.find --exits),
          ~w(--arguments :maps.find path.exs)
        ] do
      assert catch_exit(Diff.run(args)) == {:shutdown, 3}
    end
  end

  @tag :full
  @tag :tlc
  test "tuple position boundaries and invalid tuples agree with the BEAM" do
    assert :ok = Diff.run(~w(--arguments :erlang.element))
    assert_received {:mix_shell, :info, ["9 matched, 0 different, 0 incomplete"]}
  end

  @tag :full
  @tag :tlc
  test "an invalid counter update leaves the absent row absent" do
    assert :ok = Diff.run(~w(--arguments :ets.update_counter --case 14))
    assert_received {:mix_shell, :info, ["MATCHED " <> result]}
    assert result =~ ":ets.update_counter --case 14 [:table, :missing, [{2, 1}, 1]"
  end
end
