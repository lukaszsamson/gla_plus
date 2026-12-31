# The child that Highlander runs once in the cluster: it answers `:who`
# with its node. It can have the global name `:hl_child`, so that it can
# be reached from both nodes (Highlander itself offers no way to find the
# child). `named`:
#
#   * `false`: no name;
#   * `:option`: `name: {:global, :hl_child}`, the usual way;
#   * `true`: the child registers the name itself in `init/1` and does
#     not start when it is taken: `{:error, {:already_started, pid}}`, as
#     with the option. A scenario can put Fix.HlStub.claim/1 in the place
#     of that registration.
defmodule Fix.HlChild do
  use GenServer

  # `slow`: with a number above 0 the child traps exits and takes that
  # many milliseconds to end (Highlander's README: "simply trap exits in
  # your process and add a terminate/2 callback"). For real nodes; the
  # scenarios have 0.
  def start_link(named, slow \\ 0) do
    opts = if named == :option, do: [name: {:global, :hl_child}], else: []
    GenServer.start_link(__MODULE__, {named, slow}, opts)
  end

  @impl true
  def init({named, slow}) do
    if slow > 0, do: Process.flag(:trap_exit, true)

    if named == true and claim(:hl_child) == :no,
      do: {:stop, {:already_started, :global.whereis_name(:hl_child)}},
      else: {:ok, {node(), slow}}
  end

  def claim(name), do: :global.register_name(name, self())

  @impl true
  def handle_info({:who, from}, {node, _} = state) do
    send(from, {:i_am, node})
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, {_node, slow}) do
    if slow > 0, do: Process.sleep(slow)
    :ok
  end
end

# Wait for name exchange before claiming the child's name. The lock
# excludes a claim during conflict resolution, but without this wait
# a claim can also precede the exchange (step 155).
defmodule Fix.HlStub do
  def claim(name) do
    :ok = :global.sync()
    :global.register_name(name, self())
  end
end

defmodule Fix.HlClient do
  @compile {:no_warn_undefined, Highlander}
  @child :hl_child

  # The child's node, asked through its global name. A name can still
  # point to a process that is gone (the name server of this node has not
  # seen it go): then once more.
  def ask do
    case :global.whereis_name(@child) do
      :undefined ->
        ask()

      pid ->
        ref = Process.monitor(pid)
        send(pid, {:who, self()})

        receive do
          {:i_am, node} ->
            Process.demonitor(ref, [:flush])
            node

          {:DOWN, ^ref, :process, _, _} ->
            ask()
        end
    end
  end

  # For a scenario with `clock: :quiet`, where time passes only when no
  # process can take a step: after six seconds everything that was going
  # to happen has happened. Then one question, and no second try.
  def ask_when_quiet do
    Process.sleep(6_000)

    case :global.whereis_name(@child) do
      :undefined ->
        :nobody

      pid ->
        send(pid, {:who, self()})

        receive do
          {:i_am, node} -> node
        after
          1_000 -> :no_answer
        end
    end
  end

  def await_alone do
    if Node.list() != [], do: await_alone()
  end

  # until this node's name server has dropped the child's name
  def await_gone do
    if :global.whereis_name(@child) != :undefined, do: await_gone()
  end

  defp act(hl, how) do
    case how do
      :stop -> :ok = GenServer.stop(hl)
      :kill -> Process.exit(hl, :kill)
      :kill_child -> Process.exit(:global.whereis_name(@child), :kill)
    end

    :ok
  end

  ## The owner goes, or its child. The processes are started in a fixed
  ## order: first Highlander, supervisor, child, second Highlander, and
  ## after the takeover its supervisor and child.

  # both Highlanders on one node
  def solo(spec, how) do
    {:ok, hl} = GenServer.start(Highlander, spec)
    {:ok, _watcher} = GenServer.start(Highlander, spec)
    act(hl, how)
  end

  # one on each node: the left Highlander has its child, then the right
  # one is started and watches it
  def start_owner(spec, other) do
    {:ok, hl} = GenServer.start(Highlander, spec)
    send(other, :go)
    hl
  end

  def disconnect_owner(owner) do
    receive do: (:watching -> :ok)
    Node.disconnect(node(owner))
  end

  def owner(spec, other, how) do
    hl = start_owner(spec, other)
    receive do: (:watching -> :ok)
    act(hl, how)
  end

  def watcher(spec, other) do
    receive do: (:go -> :ok)
    {:ok, _hl} = GenServer.start(Highlander, spec)
    send(other, :watching)
    :ok
  end

  def owner_ask(spec, other, how) do
    :ok = owner(spec, other, how)
    ask()
  end

  def watcher_ask(spec, other) do
    :ok = watcher(spec, other)
    ask()
  end

  ## the nodes part and find each other again

  # One beginning: the left Highlander is started and has its child, the
  # left client cuts the connection. The right client waits until its
  # node has seen that (no other node, the child's name gone), starts the
  # right Highlander and connects the nodes again. Registration itself
  # may reconnect them during the start. The processes start in a fixed
  # order: left Highlander, supervisor, child, right Highlander,
  # supervisor, child, and then whatever the heal brings.
  def part_left(spec, other) do
    {:ok, _hl} = GenServer.start(Highlander, spec)
    true = Node.disconnect(node(other))
    :ok
  end

  def part_right(spec, other) do
    await_alone()
    await_gone()
    {:ok, _hl} = GenServer.start(Highlander, spec)
    true = Node.connect(node(other))
    :ok
  end

  # the same, and after the heal each side asks the child for its node
  def part_left_ask(spec, other) do
    :ok = part_left(spec, other)
    receive do: (:healed -> :ok)
    ask_when_quiet()
  end

  def part_right_ask(spec, other) do
    :ok = part_right(spec, other)
    send(other, :healed)
    ask_when_quiet()
  end
end

defmodule Fix.HlProps do
  ## two Highlanders of the scenario's own, :lhl and :rhl

  # A Highlander that has started its child keeps the supervisor's pid.
  def owner?(view, name) do
    case Map.get(view.state, name) do
      %{pid: _} -> view.alive[name]
      _ -> false
    end
  end

  def owners(view), do: {owner?(view, :lhl), owner?(view, :rhl)}
  def at_most_one_owner(view), do: owners(view) != {true, true}
  def exactly_one_owner(view), do: owner?(view, :lhl) != owner?(view, :rhl)

  # observe / finally: what the two clients were told
  def answers(view), do: {owners(view), view.result.lcli, view.result.rcli}

  def same_answer(view) do
    case {view.result.lcli, view.result.rcli} do
      {{:ok, node}, {:ok, node}} -> true
      _ -> false
    end
  end

  # The children that are alive (`lifecycle: true`). A child is started
  # by a supervisor, and a supervisor is a process started during the
  # run; a Highlander of the scenario's own is not.
  def children(view), do: kids(view.history, view.started)

  defp kids([], _started), do: 0

  defp kids([{:start, pid, creator} | rest], started) do
    if :lists.keymember(creator, 1, started) and :lists.member({pid, true}, started),
      do: 1 + kids(rest, started),
      else: kids(rest, started)
  end

  defp kids([_ | rest], started), do: kids(rest, started)

  def at_most_one_child(view), do: children(view) <= 1
  def one_child(view), do: children(view) == 1

  ## Highlanders that a client starts, in the fixed order of
  ## Fix.HlClient: Highlander, supervisor, child, Highlander, supervisor,
  ## child, and then what comes later. In the three-node cut only,
  ## the name server may start a resolver between any two of these
  ## starts. Remove it by parent before identifying the children.
  defp trees(%{history: history, started: started}), do: without_resolvers(history, started)
  defp trees(view), do: view.started

  defp without_resolvers([], started), do: started

  defp without_resolvers([{:start, pid, :global_name_server} | rest], started),
    do: without_resolvers(rest, :lists.keydelete(pid, 1, started))

  defp without_resolvers([_ | rest], started), do: without_resolvers(rest, started)

  defp alive_count([]), do: 0
  defp alive_count([{_pid, true} | rest]), do: 1 + alive_count(rest)
  defp alive_count([_ | rest]), do: alive_count(rest)

  # invariant: the first child and the second are not alive together
  def never_both_children(view) do
    case trees(view) do
      [_, _, {_, true}, _, _, {_, true} | _] -> false
      _ -> true
    end
  end

  # finally: one child. At the end of a run the resolver's process is
  # gone, so what is alive of the later ones are children that a
  # supervisor started again.
  def one_child_at_the_end(view) do
    case trees(view) do
      [_, _, first, _, _, second | later] -> alive_count([first, second | later]) == 1
      [_, _, first | _] -> alive_count([first]) == 1
      _ -> false
    end
  end

  defp flags([]), do: []
  defp flags([{_pid, alive} | rest]), do: [alive | flags(rest)]

  # observe: who is alive, in the order of starting
  def alive(view), do: flags(view.started)

  # For the three-node cut the only failure we are looking for is
  # both Highlanders, both supervisors and both children still alive.
  def one_child_or_both_trees(view) do
    one_child_at_the_end(view) or
      (alive(view) == [true, true, true, true, true, true] and length(trees(view)) == 6)
  end

  # ... and what the clients were told
  def alive_and_told(view), do: {flags(view.started), view.result.lcli, view.result.rcli}
end
