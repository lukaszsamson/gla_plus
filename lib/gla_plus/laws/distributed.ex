defmodule GlaPlus.Laws.Distributed do
  @moduledoc """
  The functions behind the laws for programs on several nodes that
  `GlaPlus.Laws` gives as entries of `finally:`, `invariants:` and
  `observe:` (`GlaPlus.Laws.converges/3`, `at_most_one/3`,
  `exactly_one/3`, `ends_linked/1`, `live_owner_kept/4`, `owners/3`,
  `holders_alive/3`), the predicates of `cover:` that it gives
  (`covers_partition/2`, `covers_node_down/1`), and the process of
  `GlaPlus.Laws.partition_heals/3`.

  They are functions of the view like any property function, and are
  translated with the scenario's code; a counterexample names them
  (`GlaPlus.Laws.Distributed.converges/4`). Use the entries: what the
  functions are given beside the view is an arrangement between
  `GlaPlus.Laws` and this module.

  `instances` is a list of `{node, instance}`; a node that is stopped
  (`view.down`) has no instance, and the node `nil` is no node: never
  down and linked to every other.
  """

  @typedoc "The view of the model's state a property function is given."
  @type view :: map()
  @type instances :: [{node() | nil, term()}]
  @type mode :: :linked | :always

  @doc "What every instance of a node that is up is observed with is the same."
  @spec converges(view(), term(), instances(), mode()) :: boolean()
  def converges(view, observe, instances, mode) do
    seen = up(view, instances)
    not applies?(view, seen, mode) or same?(observations(view, observe, seen))
  end

  @doc "The predicate is true of at most one instance of a node that is up."
  @spec at_most_one(view(), term(), instances(), mode()) :: boolean()
  def at_most_one(view, pred, instances, mode) do
    seen = up(view, instances)
    not applies?(view, seen, mode) or count(view, pred, seen) <= 1
  end

  @doc "The predicate is true of one instance of a node that is up, and of no other."
  @spec exactly_one(view(), term(), instances(), mode()) :: boolean()
  def exactly_one(view, pred, instances, mode) do
    seen = up(view, instances)
    not applies?(view, seen, mode) or count(view, pred, seen) == 1
  end

  @doc "Every two of the nodes that are up have a link."
  @spec ends_linked(view(), [node()]) :: boolean()
  def ends_linked(view, nodes), do: linked?(view, up(view, pairs(nodes)))

  @doc "For `cover:`: both nodes are up and have no link (`GlaPlus.Laws.covers_partition/2`)."
  @spec covers_partition(view(), node(), node()) :: boolean()
  def covers_partition(view, a, b) do
    not :lists.member(a, view.down) and not :lists.member(b, view.down) and
      not :lists.member({a, b}, view.links) and not :lists.member({b, a}, view.links)
  end

  @doc "For `cover:`: the node is stopped (`GlaPlus.Laws.covers_node_down/1`)."
  @spec covers_node_down(view(), node()) :: boolean()
  def covers_node_down(view, node), do: :lists.member(node, view.down)

  @doc """
  A key that processes still alive were seen to hold is held by one of
  them on every instance.
  """
  @spec live_owner_kept(view(), term(), term(), instances(), mode()) :: boolean()
  def live_owner_kept(view, claims, holder, instances, mode) do
    seen = up(view, instances)

    not applies?(view, seen, mode) or
      owned?(view, live_claims(view, call(claims, view)), holder, seen)
  end

  defp owned?(view, live, holder, seen), do: kept?(view, live, live, holder, seen)

  @doc """
  Every process that an instance names as a holder (of a name, a lock,
  a claim) is alive: no instance of a node that is up holds anything for
  a process that has ended.
  """
  @spec holders_alive(view(), term(), instances(), mode()) :: boolean()
  def holders_alive(view, holders, instances, mode) do
    seen = up(view, instances)
    not applies?(view, seen, mode) or all_alive?(view, holders, seen)
  end

  defp all_alive?(_view, _holders, []), do: true

  defp all_alive?(view, {mod, fun} = holders, [{_node, instance} | rest]),
    do:
      each_alive?(view, apply(mod, fun, [view, instance])) and
        all_alive?(view, holders, rest)

  defp each_alive?(_view, []), do: true

  defp each_alive?(view, [holder | rest]),
    do: alive?(view, pid_of(view, holder)) and each_alive?(view, rest)

  @doc """
  For `observe:`, what `live_owner_kept/5` compares: for every key that
  a process still alive was seen to hold, `{key, those processes,
  [{instance, who holds it there}]}`.
  """
  @spec owners(view(), term(), term(), instances()) :: [{term(), [pid()], [{term(), term()}]}]
  def owners(view, claims, holder, instances) do
    live = live_claims(view, call(claims, view))
    report(view, keys(live, []), live, holder, up(view, instances))
  end

  @doc """
  The process `GlaPlus.Laws.partition_heals/3` adds: takes the links from
  its node to `nodes`, waits `pause` milliseconds, and makes them again.
  """
  @spec cut_and_heal([node()], non_neg_integer()) :: :ok
  def cut_and_heal(nodes, pause) do
    cut(nodes)
    if pause > 0, do: Process.sleep(pause)
    heal(nodes)
  end

  defp cut([]), do: :ok

  defp cut([node | rest]) do
    Node.disconnect(node)
    cut(rest)
  end

  defp heal([]), do: :ok

  defp heal([node | rest]) do
    Node.connect(node)
    heal(rest)
  end

  ## the instances that are looked at

  defp pairs([]), do: []
  defp pairs([node | rest]), do: [{node, node} | pairs(rest)]

  # the instances of the nodes that are not stopped
  defp up(_view, []), do: []

  defp up(view, [{node, _instance} = one | rest]) do
    if :lists.member(node, view.down), do: up(view, rest), else: [one | up(view, rest)]
  end

  defp applies?(_view, _seen, :always), do: true
  defp applies?(view, seen, :linked), do: linked?(view, seen)

  defp linked?(_view, []), do: true

  defp linked?(view, [{node, _instance} | rest]),
    do: linked_to?(view, node, rest) and linked?(view, rest)

  defp linked_to?(_view, _node, []), do: true

  defp linked_to?(view, node, [{other, _instance} | rest]) do
    (node == nil or other == nil or node == other or
       :lists.member({node, other}, view.links) or :lists.member({other, node}, view.links)) and
      linked_to?(view, node, rest)
  end

  ## what an instance is observed with

  defp observations(_view, _observe, []), do: []

  defp observations(view, observe, [{_node, instance} | rest]),
    do: [observe(view, observe, instance) | observations(view, observe, rest)]

  defp observe(view, :state, name), do: Map.get(view.state, name)
  defp observe(view, :result, name), do: Map.get(view.result, name)
  defp observe(view, {mod, fun}, instance), do: apply(mod, fun, [view, instance])

  defp same?([]), do: true
  defp same?([_one]), do: true
  defp same?([a, b | rest]), do: a == b and same?([b | rest])

  defp count(_view, _pred, []), do: 0

  # (a predicate that returns anything but true or false is an error of
  # the law, not a false: it raises, and the check stops with the property
  # function's error instead of counting it)
  defp count(view, {mod, fun} = pred, [{_node, instance} | rest]) do
    case apply(mod, fun, [view, instance]) do
      true -> 1 + count(view, pred, rest)
      false -> count(view, pred, rest)
      other -> :erlang.error({:not_a_boolean, {mod, fun}, instance, other})
    end
  end

  ## who holds a key

  defp call({mod, fun}, view), do: apply(mod, fun, [view])

  # the claims of processes that are alive, each as {key, pid}
  defp live_claims(_view, []), do: []

  defp live_claims(view, [{key, owner} | rest]) do
    pid = pid_of(view, owner)

    if alive?(view, pid),
      do: [{key, pid} | live_claims(view, rest)],
      else: live_claims(view, rest)
  end

  # a process of the scenario by its name, or the pid as it is
  defp pid_of(view, owner), do: Map.get(view.pids, owner, owner)

  defp alive?(view, pid),
    do:
      named_alive?(view, pid, Map.to_list(view.pids)) or :lists.member({pid, true}, view.started)

  defp named_alive?(_view, _pid, []), do: false

  defp named_alive?(view, pid, [{name, named} | rest]),
    do: (named == pid and Map.get(view.alive, name) == true) or named_alive?(view, pid, rest)

  defp owners_of([], _key), do: []
  defp owners_of([{key, pid} | rest], key), do: [pid | owners_of(rest, key)]
  defp owners_of([_other | rest], key), do: owners_of(rest, key)

  defp kept?(_view, [], _live, _holder, _seen), do: true

  defp kept?(view, [{key, _pid} | rest], live, holder, seen),
    do:
      held?(view, key, owners_of(live, key), holder, seen) and
        kept?(view, rest, live, holder, seen)

  defp held?(_view, _key, _owners, _holder, []), do: true

  defp held?(view, key, owners, {mod, fun} = holder, [{_node, instance} | rest]),
    do:
      :lists.member(pid_of(view, apply(mod, fun, [view, instance, key])), owners) and
        held?(view, key, owners, holder, rest)

  defp keys([], seen), do: :lists.reverse(seen)

  defp keys([{key, _pid} | rest], seen),
    do: if(:lists.member(key, seen), do: keys(rest, seen), else: keys(rest, [key | seen]))

  defp report(_view, [], _live, _holder, _seen), do: []

  defp report(view, [key | rest], live, holder, seen),
    do: [
      {key, owners_of(live, key), holders(view, key, holder, seen)}
      | report(view, rest, live, holder, seen)
    ]

  defp holders(_view, _key, _holder, []), do: []

  defp holders(view, key, {mod, fun} = holder, [{_node, instance} | rest]),
    do: [
      {instance, pid_of(view, apply(mod, fun, [view, instance, key]))}
      | holders(view, key, holder, rest)
    ]
end
