defmodule GlaPlus.Step94TranslationFixesTest do
  @moduledoc """
  Two defects of the translation that `Group.Replica` on two nodes ran
  into (step 94), each with what the BEAM gives for the same code.

  `node/0` in a two-node scenario, where its value is used after a
  `case` or a call that the generated module continues in a definition
  of its own: the value named a variable that definition did not have
  (TLC: "Unknown operator: `x29900'"). The same functions on two real
  nodes give what the model gives.

  A `receive` whose guard has `or` over the message as a whole: the
  guard goes on in definitions of their own, which did not have the
  message ("Unknown operator: `gla_m'").
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Fuzz, RealRuns, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 600_000

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_node_value_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, ["test/fixtures/node_value.ex"])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  @tag :full
  test "a receive with a guard of several alternatives on the whole message" do
    exprs = [
      ~S|send(self(), {:b, 1, 2}); send(self(), {:a, 1}); receive do m when (elem(m, 0) == :a and tuple_size(m) == 2) or (elem(m, 0) == :c and tuple_size(m) == 3) -> m after 0 -> :none end|,
      ~S|send(self(), :atom); send(self(), {:c, 1, 2}); send(self(), {:a, 1}); first = receive do m when (elem(m, 0) == :a and tuple_size(m) == 2) or (elem(m, 0) == :c and tuple_size(m) == 3) or (elem(m, 0) == :d and tuple_size(m) == 1) -> m after 0 -> :none end; {first, receive do m -> m end}|,
      ~S|send(self(), {:b, 1}); send(self(), {}); receive do m when (elem(m, 0) == :a and tuple_size(m) == 2) or (elem(m, 0) == :c and tuple_size(m) == 3) -> m after 0 -> :none end|,
      ~S|x = :c; send(self(), {:c, 1, 2}); receive do m when (elem(m, 0) == :a and tuple_size(m) == 2) or (elem(m, 0) == x and tuple_size(m) == 3) -> {x, m} after 0 -> :none end|
    ]

    assert Fuzz.compare(exprs) == List.duplicate(:same, length(exprs))
  end

  for fun <- [:after_case, :in_message] do
    if fun not in [:after_case], do: @tag(:full)

    test "#{fun}: the model's outcome is the nodes'", %{dir: dir} do
      r =
        Check.run(%{
          name: "node_value_#{unquote(fun)}",
          files: ["test/fixtures/node_value.ex"],
          nodes: [left: [:alice], right: [:bob]],
          clients: [
            alice: {Fix.NodeValue, unquote(fun), [{:pid, :bob}]},
            bob: {Fix.NodeValue, unquote(fun), [{:pid, :alice}]}
          ],
          keep_alive: [:alice, :bob],
          checks: [:one_outcome]
        })

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      outcomes = for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob})
      assert [RealRuns.two(dir, Fix.NodeValue, unquote(fun), unquote(fun))] == outcomes
    end
  end
end
