# Compiled code that a scenario names with `modules:` and `ebin:`, for the
# replay on real nodes (test/step131_replay_review_test.exs): the script
# puts its stops into this module too. (As sends_cuts/1 of
# test/fixtures/replay_nodes.ex.)
defmodule Fix.ReplayFar do
  def sends_cuts(bob) do
    send(bob, :first)
    true = Node.disconnect(node(bob))
    send(bob, {:ask, self()})
    receive do: ({:answer, x} -> x)
  end
end
