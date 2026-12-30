# elixir mutants.exs DEPS_DIR LIBS_DIR OUT_DIR
#
# Copies of modules of Horde with one thing broken, one directory of beams for each. Nobody
# loads them here: a check reads them before the originals (one.sh NAME MUTANT_DIR).
[deps, libs, out] = System.argv()
for ebin <- Path.wildcard(Path.join(libs, "*/ebin")), do: Code.prepend_path(ebin)
Code.put_compiler_option(:debug_info, true)
Code.put_compiler_option(:ignore_module_conflict, true)

mutants = [
  # the loser of a name conflict is left alone
  no_conflict_exit:
    {"registry_impl.ex",
     "      Process.exit(other_pid, {:name_conflict, {key, other_value}, state.name, pid})\n",
     "      _ = other_value\n"},
  # it is ended, and not told why
  conflict_untold:
    {"registry_impl.ex",
     "Process.exit(other_pid, {:name_conflict, {key, other_value}, state.name, pid})",
     "Process.exit(other_pid, {:name_conflict, other_value})"},
  # the entry of a dead process goes from the tables of its node and stays in the CRDT
  dead_kept:
    {"registry_impl.ex", "          Enum.map(keys, fn key -> {:key, key} end),\n",
     "          [],\n"},
  # an unregistered name stays in the CRDT
  unregister_kept:
    {"registry_impl.ex",
     "    DeltaCrdt.delete(crdt_name(state.name), {:key, key}, :infinity)\n\n    unregister_local",
     "    unregister_local"},
  # a process of a node that is gone is found
  lookup_dead:
    {"registry.ex",
     "    Node.list() |> Enum.member?(n) &&\n      :erpc.call(n, Process, :alive?, [pid])\n",
     "    not Enum.member?(Node.list(), n) || :erpc.call(n, Process, :alive?, [pid])\n"},
  # a repair, for the finding about unregister/2: only the owner's entry goes
  fixed_unregister:
    {"registry_impl.ex",
     "    DeltaCrdt.delete(crdt_name(state.name), {:key, key}, :infinity)\n\n    unregister_local",
     """
         if match?([{_, _, {^pid, _}}], :ets.lookup(state.keys_ets_table, key)),
           do: DeltaCrdt.delete(crdt_name(state.name), {:key, key}, :infinity)

         unregister_local
     """
     |> String.trim_trailing()},
  # the children of a dead member are forgotten
  no_takeover:
    {"dynamic_supervisor_impl.ex",
     "                  {_response, state} = add_child(randomize_child_id(child_spec), state)\n",
     ""},
  # they are started twice
  double_takeover:
    {"dynamic_supervisor_impl.ex",
     "                  {_response, state} = add_child(randomize_child_id(child_spec), state)\n",
     "                  {_response, state} = add_child(randomize_child_id(child_spec), state)\n                  {_response, state} = add_child(randomize_child_id(child_spec), state)\n"},
  # the entry of the lost node's child stays beside that of the new one
  old_entry_kept:
    {"dynamic_supervisor_impl.ex",
     "                  DeltaCrdt.delete(crdt_name(state.name), {:process, child_spec.id}, :infinity)\n",
     ""},
  # the new child of a takeover runs and is written down nowhere
  takeover_unrecorded:
    {"dynamic_supervisor_impl.ex",
     "                  {_response, state} = add_child(randomize_child_id(child_spec), state)\n",
     "                  _ = Horde.ProcessesSupervisor.start_child(supervisor_name(state.name), randomize_child_id(child_spec))\n"},
  # what lookup/2 of Horde's branch main does for a process of a node that is not connected
  lookup_raises:
    {"registry.ex", "    Node.list() |> Enum.member?(n) &&\n",
     "    Enum.member?(Node.list(), n) || raise(ArgumentError, \"noconnection\")\n\n"},
  # the entry of a terminated child stays in the CRDT
  terminated_kept:
    {"dynamic_supervisor_impl.ex",
     "    DeltaCrdt.delete(crdt_name(state.name), {:process, child_id}, :infinity)\n\n    {reply, new_state}",
     "    {reply, new_state}"},
  # a repair, for the finding about process_pid_to_id: the row of the pid goes too
  fixed_pid_row:
    {"dynamic_supervisor_impl.ex",
     "  defp terminate_child(child, state) do\n    child_id = child.id\n",
     "  defp terminate_child(child, state) do\n    child_id = child.id\n    {_, _, pid} = get_item(state.processes_by_id, child_id)\n    delete_item(state.process_pid_to_id, pid)\n"}
]

for {name, {file, from, to}} <- mutants do
  source = File.read!(Path.join([deps, "horde/lib/horde", file]))
  [_, _] = String.split(source, from)
  dir = Path.join(out, to_string(name))
  File.rm_rf!(dir)
  File.mkdir_p!(dir)

  for {module, beam} <-
        Code.compile_string(String.replace(source, from, to), "lib/horde/" <> file),
      do: File.write!(Path.join(dir, "#{module}.beam"), beam)

  IO.puts(name)
end
