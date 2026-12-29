# elixir pid_rows.exs [N]          (HORDE_PATH=dir: another version of Horde)
#
# N times start_child/2 and terminate_child/2 on one node: a row for each child stays in the
# table process_pid_to_id of Horde.DynamicSupervisorImpl. One node is enough.
Mix.install(
  case System.get_env("HORDE_PATH") do
    nil -> [{:horde, "0.10.0"}, {:delta_crdt, "0.6.6"}]
    path -> [{:horde, path: path}]
  end
)

{:ok, _} = Horde.DynamicSupervisor.start_link(name: :sup, strategy: :one_for_one)
:logger.set_primary_config(:level, :none)
n = String.to_integer(List.first(System.argv()) || "1000")

for i <- 1..n do
  spec = %{id: i, start: {Agent, :start_link, [fn -> i end]}}
  {:ok, pid} = Horde.DynamicSupervisor.start_child(:sup, spec)
  :ok = Horde.DynamicSupervisor.terminate_child(:sup, pid)
end

Process.sleep(1000)
state = :sys.get_state(:sup)
IO.inspect(Horde.DynamicSupervisor.which_children(:sup), label: "children")
IO.inspect(:ets.info(state.processes_by_id, :size), label: "rows by id")
IO.inspect(:ets.info(state.process_pid_to_id, :size), label: "rows by pid after #{n} children")
