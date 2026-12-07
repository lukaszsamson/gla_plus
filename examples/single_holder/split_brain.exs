# An instance of Example.Holder on each of two nodes; an operator on the
# right node takes the link away and makes it again.
# Expected: a counterexample of at_most_one/1 (both are holders while
# the nodes are apart).
%{
  name: "example_split_brain",
  files: ["holder.ex"],
  nodes: [left: [:alpha], right: [:beta, :operator]],
  servers: [alpha: {Example.Holder, :recheck}, beta: {Example.Holder, :recheck}],
  clients: [operator: {Example.Operator, :partition, [{:pid, :alpha}]}],
  invariants: [{Example.HolderLaws, :at_most_one}]
}
