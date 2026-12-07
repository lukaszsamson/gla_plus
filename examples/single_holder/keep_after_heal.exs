# As after_heal.exs, with instances that keep what they have when a
# node comes back.
# Expected: a counterexample of exactly_one/1 (two holders at the end).
%{
  name: "example_keep_after_heal",
  files: ["holder.ex"],
  nodes: [left: [:alpha], right: [:beta, :operator]],
  servers: [alpha: {Example.Holder, :keep}, beta: {Example.Holder, :keep}],
  clients: [operator: {Example.Operator, :partition, [{:pid, :alpha}]}],
  finally: [{Example.HolderLaws, :exactly_one}]
}
