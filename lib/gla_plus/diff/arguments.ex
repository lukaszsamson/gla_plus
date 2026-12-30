defmodule GlaPlus.Diff.Arguments do
  @moduledoc false

  alias GlaPlus.Diff.Storage

  # Keep a valid call first. Change one argument at a time, so that
  # exceptions from another invalid position cannot mask the result.
  @tuple {:a, :b}
  @map %{a: 1}
  @calls [
    {":erlang.element", [1, @tuple], [[0, 2, 3, -1, :bad], [{}, [], :bad]]},
    {":erlang.setelement", [1, @tuple, :x], [[0, 2, 3, -1, :bad], [{}, [], :bad], []]},
    {":erlang.make_tuple", [2, :value], [[0, -1, :bad], []]},
    {":erlang.list_to_tuple", [[:a]], [[[], [:a | :tail], {}, 1]]},
    {":erlang.tuple_to_list", [@tuple], [[{}, [], 1]]},
    {":erlang.binary_part", ["abc", 1, 1],
     [["", [], :bad], [-1, 2, 3, :bad], [0, -1, -2, 2, 3, :bad]]},
    {":binary.at", ["abc", 1], [["", [], :bad], [0, -1, 2, 3, :bad]]},
    {":erlang.integer_to_binary", [35, 10], [[-35, :bad], [1, 2, 36, 37, :bad]]},
    {":erlang.list_to_integer", [~c"42"], [[[], ~c"-7", ~c"+4", ~c"7x", [49 | :tail], "4"]]},
    {":erlang.iolist_to_binary", [[1, "b"]],
     [[[], [0, 255], [-1], [256], [1 | "a"], [1 | :tail], 1]]},
    {":maps.find", [:a, @map], [[:absent, 1], [%{}, [], :bad, 1]]},
    {":maps.get", [:a, @map, :default], [[:absent, 1], [%{}, [], :bad, 1], []]},
    {":lists.keyfind", [:a, 1, [@tuple]],
     [[:absent], [0, -1, :bad, 2, 3], [[], [1], :bad, [1 | :tail]]]},
    {":erlang.is_process_alive", [:self], [[0, :bad, :ref, {}]]},
    {":erlang.register", [:gla_test_name, :self], [[:undefined, 1, "name"], [:bad, 0, :ref]]},
    {":erlang.demonitor", [:ref], [[:self, :bad, 0, {}]]},
    {":erlang.read_timer", [:ref], [[:self, :bad, 0, {}]]},
    {":erlang.cancel_timer", [:ref], [[:self, :bad, 0, {}]]}
  ]

  @names Enum.map(@calls, &elem(&1, 0))

  def targets, do: @names ++ Storage.targets()
  def helpers(_), do: ""

  def probes(target) when target in @names do
    {^target, args, variants} = List.keyfind(@calls, target, 0)

    changed =
      for {values, i} <- Enum.with_index(variants),
          value <- values,
          do: List.replace_at(args, i, value)

    for row <- [args | changed] do
      call = Enum.map_join(row, ", ", &argument/1)
      {row, "#{target}(#{call})"}
    end
  end

  def probes(target), do: Storage.cases(target)

  # Call across the module boundary to keep invalid literals from being
  # folded into a raise before the model or the VM executes the BIF.
  defp argument(:self), do: "self()"
  defp argument(:ref), do: "make_ref()"
  defp argument(value), do: "__MODULE__.input(#{inspect(value, charlists: :as_lists)})"
end
