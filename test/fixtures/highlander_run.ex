# For a real node only (never part of a model): starts the unmodified
# Highlander the way its README says, as a child of a supervisor, and
# says what there is on the node.
defmodule Fix.HlRun do
  @compile {:no_warn_undefined, Highlander}

  # `{Highlander, child_spec}` under a one_for_one supervisor that is
  # registered as :hl_top (not linked to the caller, a short-lived
  # process of `:peer.call`). `restart` is the restart of the Highlander.
  def start(named, restart \\ :permanent, slow \\ 0) do
    spec = %{id: :one, start: {Fix.HlChild, :start_link, [named, slow]}}
    hl = Supervisor.child_spec({Highlander, spec}, restart: restart)
    caller = self()

    spawn(fn ->
      Process.flag(:trap_exit, true)
      res = Supervisor.start_link([hl], strategy: :one_for_one, name: :hl_top)
      send(caller, {:hl_top, res})
      receive do: ({:EXIT, _, reason} -> :persistent_term.put(:hl_top_exit, reason))
    end)

    receive do
      {:hl_top, {:ok, _}} -> :ok
      {:hl_top, other} -> other
    after
      5_000 -> :timeout
    end
  end

  def top_exit, do: :persistent_term.get(:hl_top_exit, :none)

  def highlander do
    case Process.whereis(:hl_top) && Supervisor.which_children(:hl_top) do
      [{_, pid, _, _}] when is_pid(pid) -> pid
      _ -> nil
    end
  end

  # the children alive on this node
  def children do
    for pid <- Process.list(),
        {:dictionary, dict} <- [Process.info(pid, :dictionary)],
        Keyword.get(dict, :"$initial_call") == {Fix.HlChild, :init, 1},
        do: pid
  end

  # what this node sees: {children here, the Highlander here owns?, where the names point}
  def status do
    hl = highlander()

    owner =
      try do
        hl && Map.has_key?(:sys.get_state(hl, 1_000), :pid)
      catch
        _, _ -> :unknown
      end

    {length(children()), owner, name_node(:hl_child), name_node({Highlander, :one})}
  end

  defp name_node(name) do
    case :global.whereis_name(name) do
      :undefined -> nil
      pid -> node(pid)
    end
  end

  def ask(timeout \\ 1_000) do
    case :global.whereis_name(:hl_child) do
      :undefined ->
        :undefined

      pid ->
        send(pid, {:who, self()})

        receive do
          {:i_am, node} -> node
        after
          timeout -> :no_answer
        end
    end
  end

  def kill_highlander, do: Process.exit(highlander(), :kill)
  def stop_highlander, do: Supervisor.terminate_child(:hl_top, :one)
  def kill_child, do: for(pid <- children(), do: Process.exit(pid, :kill))
end
