# elixir mutants.exs OUT_DIR
#
# Copies of the installed DynamicSupervisor with one thing broken (or, for
# fixed_*, repaired), one directory of beams for each. Nobody loads them: a
# check reads them through ebin:. For Elixir 1.20, and one for 1.21.
[out] = System.argv()
path = Path.join([to_string(:code.lib_dir(:elixir)), "lib", "dynamic_supervisor.ex"])
source = File.read!(path)
Code.put_compiler_option(:debug_info, true)
Code.put_compiler_option(:ignore_module_conflict, true)

for_1_20 = [
  # the supervisor ends and does not stop its children
  no_stop: [
    {"    :ok = terminate_children(children, state)\n  end",
     "    _ = {children, state}\n    :ok\n  end"}
  ],
  # it asks them to stop and does not wait
  no_wait: [
    {"    stacks = wait_children(pids, size, timers, stacks)\n", "    _ = {pids, size, timers}\n"}
  ],
  # the supervisor is not linked to its children
  no_link: [
    {"      {:ok, pid} when is_pid(pid) -> {:ok, pid}\n",
     "      {:ok, pid} when is_pid(pid) -> {Process.unlink(pid) && :ok, pid}\n"}
  ],
  # one child more than allowed
  one_more: [
    {"if map_size(children) < max_children do", "if map_size(children) <= max_children do"}
  ],
  # Release the slot on exit but never admit another child.
  first_only: [
    {"if map_size(children) < max_children do",
     "if map_size(children) < max_children and Process.put(:already_started, true) == nil do"}
  ],
  duplicate_pid: [
    {"    {:reply, reply, state}\n  end\n\n  def handle_call(:count_children",
     "    reply = case reply do\n      [a, _] -> [a, a]\n      rest -> rest\n    end\n    {:reply, reply, state}\n  end\n\n  def handle_call(:count_children"}
  ],
  # an ended child keeps its place
  place_kept: [
    {"  defp maybe_restart_child(:temporary, reason, pid, child, state) do\n    report_error(:child_terminated, reason, pid, child, state)\n    {:ok, delete_child(pid, state)}",
     "  defp maybe_restart_child(:temporary, reason, pid, child, state) do\n    report_error(:child_terminated, reason, pid, child, state)\n    {:ok, state}"}
  ],
  # as above, for a child that ended normally
  place_kept_normal: [
    {"  defp maybe_restart_child(_, :normal, pid, _child, state) do\n    {:ok, delete_child(pid, state)}",
     "  defp maybe_restart_child(_, :normal, _pid, _child, state) do\n    {:ok, state}"}
  ],
  # a child that waits for its restart does not count
  restarting_not_counted: [
    {"if map_size(children) < max_children do",
     "if length(for {_, c} <- children, elem(c, 0) != :restarting, do: c) < max_children do"}
  ],
  # the place of a crashed child is free until it is restarted
  restart_later: [
    {"        case restart_child(strategy, pid, child, state) do\n          {:ok, state} ->\n            {:ok, state}\n",
     "        case {:try_again, strategy, delete_child(pid, state)} do\n          {:ok, state} ->\n            {:ok, state}\n"},
    {"          {:try_again, state} ->\n            send(self(), {:\"$gen_restart\", pid})\n",
     "          {:try_again, _, state} ->\n            send(self(), {:again, pid, child})\n"},
    {"  def handle_info({:\"$gen_restart\", pid}, state) do\n",
     "  def handle_info({:again, pid, child}, state), do: restart_child(:one_for_one, pid, child, state) |> put_elem(0, :noreply)\n\n  def handle_info({:\"$gen_restart\", pid}, state) do\n"}
  ],
  # :transient as :permanent for :shutdown, and :temporary as :transient
  shutdown_restarts: [
    {"  defp maybe_restart_child(_, :shutdown, pid, _child, state) do",
     "  defp maybe_restart_child(:temporary, :shutdown, pid, _child, state) do"}
  ],
  temporary_restarts: [
    {"  defp maybe_restart_child(:temporary, reason, pid, child, state) do\n    report_error(:child_terminated, reason, pid, child, state)\n    {:ok, delete_child(pid, state)}",
     "  defp maybe_restart_child(:temporary, reason, pid, child, state) do\n    report_error(:child_terminated, reason, pid, child, state)\n    restart_child(pid, child, state)"},
    {"  defp mfa_for_restart({m, f, _}, :temporary), do: {m, f, :undefined}\n", ""}
  ],
  permanent_ends: [
    {"  defp maybe_restart_child(:permanent, reason, pid, child, state) do",
     "  defp maybe_restart_child(:permanent, reason, pid, child, state) when reason != :normal do"}
  ],
  # one restart more than max_restarts
  one_restart_more: [
    {"if length(restarts) <= max_restarts do", "if length(restarts) <= max_restarts + 1 do"}
  ],
  # a restart is never forgotten
  no_window: [
    {"do: then\n", "do: then + 0 * period\n"},
    {", now <= then + period,", ", now >= then,"}
  ],
  # the supervisor gives up without stopping the others
  gives_up_alone: [
    {"  def terminate(_, %{children: children} = state) do\n",
     "  def terminate(:shutdown, _), do: :ok\n\n  def terminate(_, %{children: children} = state) do\n"}
  ],
  # the child is told to stop, stays in the table and linked
  still_a_child: [
    {"        :ok = terminate_children(%{pid => info}, state)\n        {:reply, :ok, delete_child(pid, state)}",
     "        _ = info\n        Process.exit(pid, :shutdown)\n        {:reply, :ok, state}"}
  ],
  # :ok for a child that is not there
  always_ok: [
    {"        {:reply, {:error, :not_found}, state}", "        {:reply, :ok, state}"}
  ],
  # the end of a child that ended by itself meanwhile is not looked for
  no_monitor: [
    {"    ref = Process.monitor(pid)\n    Process.unlink(pid)\n",
     "    ref = make_ref()\n    Process.unlink(pid)\n    if Process.alive?(pid), do: Process.monitor(pid)\n"}
  ],
  # the reason of a child that ended by itself is not looked for
  reason_dropped: [
    {"      {:EXIT, ^pid, reason} ->\n        receive do",
     "      {:EXIT, ^pid, _} ->\n        reason = :noproc\n\n        receive do"}
  ],
  # a child that did not start is kept as one that restarts
  failure_kept: [
    {"      _ ->\n        {:reply, reply, state}",
     "      _ ->\n        {:reply, reply, save_child(self(), mfa, restart, shutdown, type, modules, state)}"}
  ],
  # nobody is killed when the time is up
  never_killed: [
    {"for pid <- Map.fetch!(timers, timer), do: Process.exit(pid, :kill)",
     "for pid <- Map.fetch!(timers, timer), do: Process.exit(pid, :shutdown)"}
  ],
  # :brutal_kill asks politely
  not_brutal: [
    {"      :brutal_kill ->\n        Process.exit(pid, :kill)",
     "      :brutal_kill ->\n        Process.exit(pid, :shutdown)"}
  ],
  # the timer of a child that ended in time is left running
  timer_left: [
    {"      if :erlang.cancel_timer(timer) == false do\n        receive do: ({:timeout, ^timer, :kill} -> :ok)\n      end\n",
     "      timer\n"}
  ],
  # as 1.19 does it: a timer that has fired and whose message is on its way
  # is not waited for
  timer_1_19: [
    {"      if :erlang.cancel_timer(timer) == false do\n        receive do: ({:timeout, ^timer, :kill} -> :ok)\n      end\n",
     "      _ = :erlang.cancel_timer(timer)\n\n      receive do\n        {:timeout, ^timer, :kill} -> :ok\n      after\n        0 -> :ok\n      end\n"}
  ],
  # a child that restarts counts as active
  restarting_active: [
    {"{active, worker, supervisor} ->\n          {active, worker + 1, supervisor}",
     "{active, worker, supervisor} ->\n          {active + 1, worker + 1, supervisor}"}
  ],
  # a child is counted twice
  counted_twice: [
    {"{active, worker, supervisor} ->\n          {active + 1, worker + 1, supervisor}",
     "{active, worker, supervisor} ->\n          {active + 2, worker + 1, supervisor}"}
  ],
  # not a mutant but a repair of stop_killed: the link stays until the child
  # has ended (an :EXIT of a child no longer known is ignored)
  fixed_link: [{"    Process.unlink(pid)\n", ""}]
]

for_1_21 = [
  # not a mutant but a repair of stop_noproc: the links are looked at anew
  # for each child that ended with :noproc
  fixed_links: [
    {"    links = links || links_snapshot()\n", "    _ = links\n    links = links_snapshot()\n"}
  ]
]

mutants = if Version.match?(System.version(), ">= 1.21.0-rc.0"), do: for_1_21, else: for_1_20

for {name, edits} <- mutants do
  changed =
    Enum.reduce(edits, source, fn {from, to}, text ->
      case String.split(text, from) do
        [a, b] -> a <> to <> b
        parts -> raise "#{name}: #{length(parts) - 1} places for #{inspect(from)}"
      end
    end)

  beams = Code.compile_string(changed, path)
  dir = Path.join(out, to_string(name))
  File.mkdir_p!(dir)
  File.write!(Path.join(dir, "Elixir.DynamicSupervisor.beam"), beams[DynamicSupervisor])
end
