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

# For three real nodes with connect_all: true (GlaPlus.ThreeNodes): the
# programs of "a third node disconnecting from the owner can start a
# second child" (test/step92_highlander_test.exs). Each Highlander says
# whether it has a child once the nodes have settled.
defmodule Fix.HlThree do
  @compile {:no_warn_undefined, Highlander}
  @child %{id: :one, start: {Fix.HlChild, :start_link, [false]}}
  @wait 1_500

  defp report(hl) do
    Process.sleep(@wait)
    {Map.has_key?(:sys.get_state(hl), :pid), Enum.sort(Node.list())}
  end

  def owner(b, _c) do
    Logger.configure(level: :none)
    {:ok, hl} = GenServer.start(Highlander, @child)
    send(b, :go)
    report(hl)
  end

  def watcher(_a, c) do
    Logger.configure(level: :none)
    receive do: (:go -> :ok)
    {:ok, hl} = GenServer.start(Highlander, @child)
    send(c, :watching)
    report(hl)
  end

  def cutter(a, _b) do
    receive do: (:watching -> :ok)
    true = Node.disconnect(node(a))
    Process.sleep(@wait)
    Enum.sort(Node.list())
  end
end

# Make the interval between a monitor DOWN and nodedown long enough
# for a second Highlander to ask global for its list of known nodes.
defmodule Fix.HlTwo do
  @compile {:no_warn_undefined, Highlander}
  @child %{id: :one, start: {Fix.HlChild, :start_link, [false]}}

  @named %{id: :one, start: {__MODULE__, :start_named, []}}

  # The same wait before the claim as in Fix.HlStub.
  def start_named do
    :ok = :global.sync()
    Fix.HlChild.start_link(true)
  end

  def left(b), do: left(b, @child)
  def right(a), do: right(a, @child)
  def named_left(b), do: left(b, @named)
  def named_right(a), do: right(a, @named)

  defp left(b, child) do
    Logger.configure(level: :none)
    {:ok, _} = GenServer.start(Highlander, child)
    true = Process.register(self(), :holder)
    send(b, :ready)
    receive do: (:cut -> :ok)
    true = Node.disconnect(node(b))
    receive do: (:connected -> :ok)
    if child == @named, do: :ok, else: report()
  end

  defp right(a, child) do
    Logger.configure(level: :none)
    # Load the modules before the cut.
    Code.ensure_loaded!(Fix.HlClient)
    {:ok, warm} = GenServer.start(Highlander, %{@child | id: :warm})
    :ok = GenServer.stop(warm)
    receive do: (:ready -> :ok)

    # dist.c cleans up pid monitors, then name monitors, then sends
    # nodedown. Keep the name monitors off the caller's mailbox.
    spawn(fn ->
      for _ <- 1..60_000, do: Process.monitor({:holder, node(a)})
      send(a, :cut)
      receive do: (:stop -> :ok)
    end)

    Fix.HlClient.await_alone()
    started = GenServer.start(Highlander, child)
    reconnected = node(a) in Node.list()
    true = Node.connect(node(a))
    send(a, :connected)

    case started do
      {:ok, _} ->
        {report(), reconnected}

      {:error,
       {{:badmatch,
         {:error, {:shutdown, {:failed_to_start_child, :one, {:already_started, pid}}}}}, _}}
      when is_pid(pid) ->
        {:already_started, node(pid), reconnected}
    end
  end

  defp report do
    :ok = :global.sync()
    Process.sleep(100)
    {length(Fix.HlRun.children()), node(:global.whereis_name({Highlander, :one}))}
  end
end
