# The same two instances and the same partition, with a law about the
# end of a run only: once the link is back and both instances have been
# told, exactly one is the holder.
# Expected: a pass.
%{
  name: "example_after_heal",
  files: ["holder.ex"],
  nodes: [left: [:alpha], right: [:beta, :operator]],
  servers: [alpha: {Example.Holder, :recheck}, beta: {Example.Holder, :recheck}],
  clients: [operator: {Example.Operator, :partition, [{:pid, :alpha}]}],
  finally: [{Example.HolderLaws, :exactly_one}]
}
