# mix gla.check campaigns/partitions/gaps/via_module.exs
#
# The model resolves {:via, module, name} for Registry only. With another
# module the name is nobody's: the call exits with :noproc in the model, and
# nothing says that the module's whereis_name/1 was not asked. On the BEAM
#
#   elixir -r campaigns/partitions/gaps/via_module.ex -e ':here = Campaign.ViaModule.run()'
%{
  name: "partitions_gap_via_module",
  files: ["campaigns/partitions/gaps/via_module.ex"],
  clients: [c1: {Campaign.ViaModule, :run, []}],
  invariants: [{Campaign.ViaModule, :here?}]
}
