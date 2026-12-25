# elixir mutants.exs OUT_DIR
#
# Copies of the installed Task.Supervised with one thing broken (or, for
# fixed_max_children, repaired), one directory of beams for each. Nobody
# loads them: a check reads them through ebin:. For Elixir 1.20.
[out] = System.argv()
path = Path.join([to_string(:code.lib_dir(:elixir)), "lib", "task/supervised.ex"])
source = File.read!(path)
Code.put_compiler_option(:debug_info, true)
Code.put_compiler_option(:ignore_module_conflict, true)

waiting = """
  defp stream_waiting_for_stop_loop(running_tasks, config) do
    receive do
"""

mutants = [
  # results as they come, and said to be in order
  unordered: [
    {"stream_deliver({:cont, acc}, max + 1, spawned, delivered,",
     "stream_any({:cont, acc}, max + 1, spawned, delivered,"},
    {"  defp stream_deliver({:suspend, acc},",
     """
       defp stream_any({:cont, acc}, max, spawned, delivered, waiting, next, config) do
         [{position, {:done, reply}} | _] = for {_, {:done, _}} = done <- waiting, do: done
         pair = config.reducer.(reply, acc)
         stream_reduce(pair, max, spawned, delivered + 1, Map.delete(waiting, position), next, config)
       end

       defp stream_deliver({:suspend, acc},\
     """}
  ],
  # the answer of a task is dropped when its time is up as well
  answer_lost: [
    {"{_, {:ok, _} = ok}} ->\n              ok\n",
     "{_, {:ok, _} = ok}} when kind == :down ->\n              ok\n\n            %{^position => {_, {:ok, _}}} ->\n              :lost\n"}
  ],
  # a task more than allowed
  one_more: [
    {"stream_deliver({:cont, acc}, max + 1, spawned,",
     "stream_deliver({:cont, acc}, max + 2, spawned,"}
  ],
  one_more_unordered: [
    {"stream_reduce(pair, max + 1, spawned, delivered + 1,",
     "stream_reduce(pair, max + 2, spawned, delivered + 1,"}
  ],
  # the first round starts one too many
  one_too_many: [
    {"      options.max_concurrency,\n", "      options.max_concurrency + 1,\n"}
  ],
  # a task that timed out counts as gone before it is dead
  gone_early: [
    {"              unlink_and_kill(pid)\n",
     "              send(parent_pid, {:timed_out, {monitor_ref, task_info.position}, :killed})\n              unlink_and_kill(pid)\n"}
  ],
  # a time that is up is reported as any other death
  no_timed_out: [
    {"if(timed_out?, do: :timed_out, else: :down)", "if(timed_out?, do: :down, else: :down)"}
  ],
  # :stop ends the helper and nothing else
  no_kill_on_stop: [
    {"    for {_ref, %{pid: pid}} <- running_tasks, do: Process.exit(pid, :kill)\n\n    for {ref, _task} <- running_tasks do\n      receive do\n        {:DOWN, ^ref, _, _, _} -> :ok\n      end\n    end\n\n",
     "    for {_ref, %{pid: pid}} <- running_tasks, do: Process.unlink(pid)\n"}
  ],
  # what the stream still has in the caller's mailbox stays there
  no_cleanup: [
    {"when kind in [:down, :timed_out] ->\n        stream_cleanup_inbox(monitor_ref)",
     "when kind in [:never] ->\n        stream_cleanup_inbox(monitor_ref)"},
    {"{{^monitor_ref, _}, _} ->\n        stream_cleanup_inbox(monitor_ref)",
     "{{^monitor_ref, :never}, _} ->\n        stream_cleanup_inbox(monitor_ref)"}
  ],
  # the consumer's raise goes through without closing the stream
  no_close_on_raise: [
    {"          kind, reason ->\n            is_function(next) && next.({:halt, []})\n            stream_close(config)\n",
     "          kind, reason ->\n            is_function(next) && next.({:halt, []})\n"}
  ],
  # tasks that are not linked to the helper, and nobody told of the owner's death
  no_link: [
    {"{:ok, spawn_link(__MODULE__, :reply,", "{:ok, spawn(__MODULE__, :reply,"},
    {"      Process.exit(pid, reason)\n    end\n\n    exit(reason)",
     "      {pid, reason}\n    end\n\n    exit(reason)"}
  ],
  # nobody stands by when the helper unlinks and kills
  no_enforcer: [
    {"{:DOWN, ^mon, _, _, _} -> Process.exit(pid, :kill)", "{:DOWN, ^mon, _, _, _} -> pid"}
  ],
  # any DOWN is taken for the helper's
  any_down: [
    {"      {:DOWN, ^monitor_ref, _, _, reason} ->\n        stream_cleanup_inbox(monitor_pid, monitor_ref)\n        exit({reason, {__MODULE__, :stream, [timeout]}})\n    end\n  end\n\n  defp stream_reduce({:cont, acc}, max,",
     "      {:DOWN, _, _, _, reason} ->\n        stream_cleanup_inbox(monitor_pid, monitor_ref)\n        exit({reason, {__MODULE__, :stream, [timeout]}})\n    end\n  end\n\n  defp stream_reduce({:cont, acc}, max,"}
  ],
  # any EXIT is taken for the helper's
  any_exit: [
    {"      {:EXIT, ^monitor_pid, _} -> stream_cleanup_inbox(monitor_ref)",
     "      {:EXIT, pid, _} when pid != monitor_ref and is_pid(monitor_pid) -> stream_cleanup_inbox(monitor_ref)"}
  ],
  # the helper's death is not heard while a task is being started
  spawn_death_lost: [
    {"      {:DOWN, ^monitor_ref, _, ^monitor_pid, reason} ->",
     "      {:DOWN, ^monitor_ref, :never, ^monitor_pid, reason} ->"}
  ],
  # the helper's death is not heard while the caller waits for results
  helper_death_lost: [
    {"      {:DOWN, ^monitor_ref, _, _, reason} ->\n        stream_cleanup_inbox(monitor_pid, monitor_ref)\n        exit({reason, {__MODULE__, :stream, [timeout]}})\n    end\n  end\n\n  defp stream_reduce({:cont, acc}, max,",
     "      {:DOWN, ^monitor_ref, _, _, :never} ->\n        stream_cleanup_inbox(monitor_pid, monitor_ref)\n        exit({:never, {__MODULE__, :stream, [timeout]}})\n    end\n  end\n\n  defp stream_reduce({:cont, acc}, max,"}
  ],
  # the element is not zipped
  no_zip: [
    {"do: {:exit, {element, reason}}, else: {:exit, reason}",
     "do: {:exit, reason}, else: {:exit, {element, reason}}"},
    {"do: {:exit, {element, :timeout}}, else: {:exit, :timeout}",
     "do: {:exit, :timeout}, else: {:exit, {element, :timeout}}"}
  ],
  # the caller of a full supervisor is not told
  max_not_told: [{"            send(parent_pid, {:max_children, monitor_ref})\n", ""}],
  # not a mutant: the reply arrives any time later, as it may on the BEAM for
  # a caller with message_queue_data: :off_heap. The model has a message in
  # the mailbox when it is sent, also with async_signals: true, so a process
  # of its own carries it.
  late_reply: [
    {"        send(reply_to, {ref, invoke_mfa(owner, mfa)})\n",
     "        message = {ref, invoke_mfa(owner, mfa)}\n        spawn(fn -> send(reply_to, message) end)\n"}
  ],
  # not a mutant but a repair of max_children: a task that ends while the
  # helper waits for :stop is taken out of the running ones
  fixed_max_children: [
    {waiting,
     waiting <>
       "      {:DOWN, ref, _, _, _} when is_map_key(running_tasks, ref) ->\n        stream_waiting_for_stop_loop(Map.delete(running_tasks, ref), config)\n\n"}
  ]
]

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
  File.write!(Path.join(dir, "Elixir.Task.Supervised.beam"), beams[Task.Supervised])
end
