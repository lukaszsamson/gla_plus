# node/0 as a value that is used later than where it is taken: after a
# `case` whose branches change tables (the generated code goes on in a
# definition of its own there). test/step94_translation_fixes_test.exs.
defmodule Fix.NodeValue do
  def after_case(other) do
    t = :ets.new(:t, [])
    true = :ets.insert(t, {:k, 1})

    {node(), node() == node(other),
     case :ets.lookup(t, :k) do
       [{_, n}] -> :ets.update_counter(t, :k, n)
       [] -> 0
     end, node(other)}
  end

  # the shape Group.Replica has it in (replica.ex:3416): a table's name
  # made between node/0 and its use
  def in_message(other) do
    :ets.new(:nv_meta, [:named_table])
    true = :ets.insert(:nv_meta, {:generation, 7})
    name = if :ets.member(:nv_meta, :generation), do: "nv", else: "no"

    {self() == other, node(),
     :ets.lookup_element(String.to_existing_atom(name <> "_meta"), :generation, 2), name}
  end
end
