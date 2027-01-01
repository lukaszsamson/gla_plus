defmodule GlaPlus.Laws.Distributed do
  @moduledoc """
  The functions behind the laws for programs on several nodes that
  `GlaPlus.Laws` gives as entries of `finally:`, `invariants:` and
  `observe:` (`GlaPlus.Laws.converges/3`, `at_most_one/3`,
  `exactly_one/3`, `ends_linked/1`, `live_owner_kept/4`, `owners/3`,
  `holders_alive/3`, `agreed_owner/4`, `at_most_once/2`,
  `bounded_concurrency/2`, `waiters_released/2`,
  `exclusive_execution/1`, `result_in/2`, `live_workers/2`, `requests_accounted_for/2`, `quiescent_mailboxes/1`,
  `at_most_once_per_request/2`, `acknowledged_writes_survive/2`, `clean_handoff/3`, `linearizable/3`,
  `fenced_writes/1`, `fenced_in_order/1`, `no_resurrection/2`, `monotonic_reads/1`,
  `demand_respected/1`, `no_events_after_cancel/1`, `delivery_accounted_for/3`,
  `causal_delivery/1`, `read_your_writes/1`, `eventually_recovered/2`,
  `cleanup_on_return/2`, `resources_in_use/2`, `answered_agrees/3`,
  `no_orphan_workers/3`, `covers_workers/2`, `membership_consistent/4`,
  `covers_membership/4`), the two predicates of `GlaPlus.Laws.answered/1`
  (`call_taken/3`, `call_answered/3`), the predicates of `cover:` that it gives
  (`covers_partition/2`, `covers_node_down/1`, `covers_unanswered/4`),
  and the process of `GlaPlus.Laws.partition_heals/3`.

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

  # (view.gla_owed says of a server and a caller whether there is a request
  # that the server took, or that timed out, and that is not answered:
  # priv/tla/GlaOwed.inc)

  @doc "The server has taken a call of the caller, and it is not answered or the caller still waits (`GlaPlus.Laws.answered/1`)."
  @spec call_taken(view(), atom(), atom()) :: boolean()
  def call_taken(view, server, caller) do
    view.gla_owed[{server, caller}] or
      view.gla_calls[caller] == {:answered, view.pids[server]}
  end

  @doc "The server has answered the call that the caller waits in and owes it no other answer, or the caller is gone."
  @spec call_answered(view(), atom(), atom()) :: boolean()
  def call_answered(view, server, caller) do
    not view.alive[caller] or
      (view.gla_calls[caller] == {:answered, view.pids[server]} and
         not view.gla_owed[{server, caller}])
  end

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
  Every instance of a node that is up names the same process as the
  owner, that process is alive, and it is one of `among` (`:any`: any
  process). `key` is `:no_key`, or `{:key, key}` for a function that is
  called with the key too.
  """
  @spec agreed_owner(view(), term(), term(), term(), instances(), mode()) :: boolean()
  def agreed_owner(view, holder, key, among, instances, mode) do
    seen = up(view, instances)
    not applies?(view, seen, mode) or agreed?(view, named(view, holder, key, seen), among)
  end

  # who each instance names, as pids
  defp named(_view, _holder, _key, []), do: []

  defp named(view, holder, key, [{_node, instance} | rest]),
    do: [pid_of(view, name_of(view, holder, key, instance)) | named(view, holder, key, rest)]

  defp name_of(view, {mod, fun}, :no_key, instance), do: apply(mod, fun, [view, instance])

  defp name_of(view, {mod, fun}, {:key, key}, instance),
    do: apply(mod, fun, [view, instance, key])

  defp agreed?(_view, [], _among), do: true

  defp agreed?(view, [first | rest], among),
    do: same?([first | rest]) and alive?(view, first) and among?(view, first, among)

  defp among?(_view, _pid, :any), do: true
  defp among?(_view, _pid, []), do: false

  defp among?(view, pid, [name | rest]),
    do: pid_of(view, name) == pid or among?(view, pid, rest)

  @doc """
  What the scenario counts as done is not more than was asked for:
  `effects` (a number, or a list, counted with its repetitions) is at
  most `requests` (a number, or a function of the view that returns a
  number or a list, counted without its repetitions).
  """
  @spec at_most_once(view(), term(), term()) :: boolean()
  def at_most_once(view, {mod, fun}, requests),
    do: size({mod, fun}, call({mod, fun}, view)) <= asked(view, requests)

  defp asked(view, {mod, fun}), do: distinct({mod, fun}, call({mod, fun}, view))
  defp asked(_view, requests), do: requests

  defp size(_fun, n) when is_integer(n), do: n
  defp size(_fun, list) when is_list(list), do: length(list)
  defp size(fun, other), do: :erlang.error({:not_a_count, fun, other})

  defp distinct(_fun, n) when is_integer(n), do: n
  defp distinct(_fun, list) when is_list(list), do: length(keys_of(list, []))
  defp distinct(fun, other), do: :erlang.error({:not_a_count, fun, other})

  defp keys_of([], seen), do: seen

  defp keys_of([one | rest], seen),
    do: if(:lists.member(one, seen), do: keys_of(rest, seen), else: keys_of(rest, [one | seen]))

  @doc "Each effect has a distinct id among the requests."
  @spec at_most_once_per_request(view(), term(), term()) :: boolean()
  def at_most_once_per_request(view, effects, requests) do
    ids = entries(view, effects)
    asked = entries(view, requests)
    length(keys_of(ids, [])) == length(ids) and included?(ids, asked)
  end

  @doc "Each active operation has a different key."
  @spec exclusive_execution(view(), term()) :: boolean()
  def exclusive_execution(view, active) do
    keys = entries(view, active)
    length(keys_of(keys, [])) == length(keys)
  end

  @doc "The number of simultaneous operations, counting repetitions, stays within the limit."
  @spec bounded_concurrency(view(), term(), non_neg_integer()) :: boolean()
  def bounded_concurrency(view, active, limit), do: length(entries(view, active)) <= limit

  @doc false
  # Whether bounded_concurrency/3 had an operation to count in a state.
  @spec concurrency_compared(view(), term(), non_neg_integer()) :: :compared | :none
  def concurrency_compared(view, active, _limit), do: any_entry(view, active)

  @doc "Each waiter has exactly one observed reply, confirmed cancellation or death."
  @spec waiters_released(view(), term(), term()) :: boolean()
  def waiters_released(view, waiters, outcomes) do
    ids = entries(view, waiters)
    length(keys_of(ids, [])) == length(ids) and released?(ids, entries(view, outcomes))
  end

  @doc false
  # Whether waiters_released/3 had a waiter to look for in a state.
  @spec waiters_compared(view(), term(), term()) :: :compared | :none
  def waiters_compared(view, waiters, _outcomes), do: any_entry(view, waiters)

  defp any_entry(view, fun), do: if(entries(view, fun) == [], do: :none, else: :compared)

  defp released?([], []), do: true

  defp released?(ids, [{id, tag} | rest]) when tag in [:reply, :cancelled, :died] do
    :lists.member(id, ids) and released?(:lists.delete(id, ids), rest)
  end

  defp released?(_, _), do: false

  @doc "Every logical request has a single final answer."
  @spec requests_accounted_for(view(), term(), term()) :: boolean()
  def requests_accounted_for(view, requests, answers) do
    accounted?(keys_of(entries(view, requests), []), entries(view, answers))
  end

  defp accounted?([], []), do: true

  defp accounted?(ids, [{id, {tag, _}} | rest]) when tag in [:ok, :error] do
    :lists.member(id, ids) and accounted?(:lists.delete(id, ids), rest)
  end

  defp accounted?(_, _), do: false

  @doc "The process result matches one of the allowed entries."
  @spec result_in(view(), atom(), [term()]) :: boolean()
  def result_in(view, name, allowed), do: :lists.member(view.result[name], allowed)

  @doc "The live count after a fixed prefix of starts lies within the bounds."
  @spec live_workers(view(), non_neg_integer(), non_neg_integer(), non_neg_integer()) :: boolean()
  def live_workers(view, low, high, skip) do
    workers = :lists.nthtail(min(skip, length(view.started)), view.started)
    count = length(for {_, true} <- workers, do: 1)
    low <= count and count <= high
  end

  @doc "Each process in the list is alive with an empty mailbox."
  @spec quiescent_mailboxes(view(), [atom()]) :: boolean()
  def quiescent_mailboxes(_view, []), do: true

  def quiescent_mailboxes(view, [name | rest]) do
    Map.get(view.alive, name) == true and Map.get(view.messages, name) == [] and
      quiescent_mailboxes(view, rest)
  end

  @doc "All confirmed writes are among the retained writes."
  @spec acknowledged_writes_survive(view(), term(), term()) :: boolean()
  def acknowledged_writes_survive(view, acknowledged, retained),
    do: included?(entries(view, acknowledged), entries(view, retained))

  @doc "No withdrawn id is present."
  @spec no_resurrection(view(), term(), term()) :: boolean()
  def no_resurrection(view, withdrawn, present),
    do: disjoint?(entries(view, withdrawn), entries(view, present))

  defp disjoint?([], _), do: true
  defp disjoint?([id | rest], all), do: not :lists.member(id, all) and disjoint?(rest, all)

  @doc "Each client sees nondecreasing versions of each key."
  @spec monotonic_reads(view(), term()) :: boolean()
  def monotonic_reads(view, reads), do: monotonic?(entries(view, reads), %{})

  defp monotonic?([], _seen), do: true

  defp monotonic?([{client, key, version} | rest], seen) when is_integer(version) do
    id = {client, key}
    version >= Map.get(seen, id, version) and monotonic?(rest, Map.put(seen, id, version))
  end

  defp monotonic?([other | _], _), do: :erlang.error({:bad_read, other})

  @doc "Each batch fits the remaining demand on its subscription."
  @spec demand_respected(view(), term()) :: boolean()
  def demand_respected(view, history), do: stream?(entries(view, history), %{}, :demand)

  @doc "A cancelled subscription receives no more events."
  @spec no_events_after_cancel(view(), term()) :: boolean()
  def no_events_after_cancel(view, history), do: stream?(entries(view, history), %{}, :cancel)

  defp stream?([], _, _), do: true

  defp stream?([{:ask, tag, n} | rest], credits, mode) when is_integer(n) and n >= 0 do
    next =
      case Map.get(credits, tag, 0) do
        :cancelled -> :cancelled
        _ when mode == :cancel -> 0
        count -> count + n
      end

    stream?(rest, Map.put(credits, tag, next), mode)
  end

  defp stream?([{:cancel, tag} | rest], credits, mode) do
    stream?(rest, Map.put(credits, tag, :cancelled), mode)
  end

  defp stream?([{:events, tag, ids} | rest], credits, mode) when is_list(ids) do
    case Map.get(credits, tag, 0) do
      :cancelled ->
        ids == [] and stream?(rest, credits, mode)

      _ when mode == :cancel ->
        stream?(rest, credits, mode)

      count ->
        left = count - length(ids)
        left >= 0 and stream?(rest, Map.put(credits, tag, left), mode)
    end
  end

  defp stream?([bad | _], _, _), do: :erlang.error({:bad_stream_event, bad})

  @doc "Every accepted event has one disposition and all event ids are unique."
  @spec delivery_accounted_for(view(), term(), term(), term()) :: boolean()
  def delivery_accounted_for(view, accepted, delivered, dropped) do
    ids = entries(view, accepted)
    outcomes = entries(view, delivered) ++ entries(view, dropped)

    length(ids) == length(outcomes) and length(keys_of(ids, [])) == length(ids) and
      included?(ids, outcomes)
  end

  @doc "A reader sees at least the highest version it has written."
  @spec read_your_writes(view(), term()) :: boolean()
  def read_your_writes(view, history), do: reads?(entries(view, history), %{})

  defp reads?([], _), do: true

  defp reads?([{:write, client, key, version} | rest], seen) when is_integer(version) do
    id = {client, key}
    floor = Map.get(seen, id, version)
    reads?(rest, Map.put(seen, id, max(floor, version)))
  end

  defp reads?([{:read, client, key, version} | rest], seen) when is_integer(version) do
    version >= Map.get(seen, {client, key}, version) and reads?(rest, seen)
  end

  defp reads?([bad | _], _), do: :erlang.error({:bad_session_event, bad})

  @doc "Each recipient has already received the declared dependencies."
  @spec causal_delivery(view(), term()) :: boolean()
  def causal_delivery(view, history), do: causal?(entries(view, history), %{})

  defp causal?([], _), do: true

  defp causal?([{recipient, id, predecessors} | rest], seen) when is_list(predecessors) do
    prior = Map.get(seen, recipient, [])
    included?(predecessors, prior) and causal?(rest, Map.put(seen, recipient, [id | prior]))
  end

  defp causal?([bad | _], _), do: :erlang.error({:bad_delivery, bad})

  @doc "Each failed probe is followed by a successful probe within the bound."
  @spec eventually_recovered(view(), term(), pos_integer()) :: boolean()
  def eventually_recovered(view, history, bound), do: recovered?(entries(view, history), bound, 0)

  defp recovered?([], _, failures), do: failures == 0
  defp recovered?([:up | rest], bound, _), do: recovered?(rest, bound, 0)

  defp recovered?([:down | rest], bound, failures),
    do: failures < bound and recovered?(rest, bound, failures + 1)

  defp recovered?([bad | _], _, _), do: :erlang.error({:bad_probe, bad})

  @doc "Each accepted id occurs once across the completions and handoffs."
  @spec clean_handoff(view(), term(), term(), term()) :: boolean()
  def clean_handoff(view, accepted, completed, handed_on) do
    ids = keys_of(entries(view, accepted), [])
    accounted = entries(view, completed) ++ entries(view, handed_on)
    length(ids) == length(accounted) and included?(ids, accounted)
  end

  @doc """
  Some sequential order of the operations respects real time and all
  replies. An operation `{start, :pending, request}` has no reply: it
  may take effect at any point after its start, or never.
  """
  @spec linearizable(view(), term(), term(), term()) :: boolean()
  def linearizable(view, history, initial, step) do
    ops = entries(view, history)

    if length(ops) > 4, do: :erlang.error({:too_many_operations, length(ops)})
    validate_times(ops, [])
    order(ops, initial, step)
  end

  defp validate_times([], _seen), do: :ok

  defp validate_times([{start, :pending, _} | rest], seen) when is_integer(start) do
    if :lists.member(start, seen), do: :erlang.error({:repeated_position, start, :pending})
    validate_times(rest, [start | seen])
  end

  defp validate_times([{start, finish, _, _} | rest], seen)
       when is_integer(start) and is_integer(finish) and start < finish do
    if :lists.member(start, seen) or :lists.member(finish, seen),
      do: :erlang.error({:repeated_position, start, finish})

    validate_times(rest, [start, finish | seen])
  end

  defp validate_times([bad | _], _seen), do: :erlang.error({:bad_operation, bad})

  # Done when every completed operation has been placed: a pending one
  # that is left over never took effect.
  defp order(ops, state, step) do
    if completed?(ops), do: try_next(ops, [], state, step), else: true
  end

  defp completed?([]), do: false
  defp completed?([{_, :pending, _} | rest]), do: completed?(rest)
  defp completed?([_op | _]), do: true

  # Any operation that started before the first outstanding response
  # can go next. Try the others too if this choice leads to a dead end.
  defp try_next([], _skipped, _state, _step), do: false

  defp try_next([{start, :pending, request} = op | rest], skipped, state, {m, f} = step) do
    remaining = skipped ++ rest

    (eligible?(remaining, start) and
       case apply(m, f, [state, request]) do
         {_any_reply, next} -> order(remaining, next, step)
         other -> :erlang.error({:bad_transition, other})
       end) or try_next(rest, [op | skipped], state, step)
  end

  defp try_next([{start, _, request, reply} = op | rest], skipped, state, {m, f} = step) do
    remaining = skipped ++ rest

    (eligible?(remaining, start) and
       case apply(m, f, [state, request]) do
         {actual, next} -> actual === reply and order(remaining, next, step)
         other -> :erlang.error({:bad_transition, other})
       end) or try_next(rest, [op | skipped], state, step)
  end

  # a pending operation has not finished: it need not go before anything
  defp eligible?([], _start), do: true
  defp eligible?([{_, :pending, _} | rest], start), do: eligible?(rest, start)
  defp eligible?([{_, finish, _, _} | rest], start), do: finish > start and eligible?(rest, start)

  defp entries(view, fun) do
    case call(fun, view) do
      list when is_list(list) -> list
      other -> :erlang.error({:not_a_list, fun, other})
    end
  end

  defp included?([], _all), do: true
  defp included?([id | rest], all), do: :lists.member(id, all) and included?(rest, all)

  @doc "Every accepted write met the fence then in force."
  @spec fenced_writes(view(), term()) :: boolean()
  def fenced_writes(view, accepted), do: fenced?(entries(view, accepted))

  defp fenced?([]), do: true

  defp fenced?([{token, fence} | rest]) when is_integer(token) and is_integer(fence),
    do: token >= fence and fenced?(rest)

  defp fenced?([other | _]), do: :erlang.error({:bad_fenced_write, other})

  @doc """
  The tokens accepted for each resource never decrease in acceptance
  order. Resources are told apart by their terms (`==`).
  """
  @spec fenced_in_order(view(), term()) :: boolean()
  def fenced_in_order(view, accepted), do: in_order?(entries(view, accepted), %{})

  defp in_order?([], _largest), do: true

  defp in_order?([{resource, token} | rest], largest) when is_integer(token) do
    token >= Map.get(largest, resource, token) and
      in_order?(rest, Map.put(largest, resource, token))
  end

  defp in_order?([other | _], _), do: :erlang.error({:bad_fenced_write, other})

  @doc """
  What a caller was answered agrees with the server: for every caller
  whose `outcome` is `{:answered, answer}`, `agrees` is true of the
  view, the caller and the answer. A caller whose outcome is `:unknown`
  or `:pending` is not looked at.
  """
  @spec answered_agrees(view(), term(), term(), [term()]) :: boolean()
  def answered_agrees(_view, _outcome, _agrees, []), do: true

  def answered_agrees(view, {mod, fun} = outcome, agrees, [caller | rest]) do
    case apply(mod, fun, [view, caller]) do
      {:answered, answer} ->
        agrees?(view, agrees, caller, answer) and answered_agrees(view, outcome, agrees, rest)

      :unknown ->
        answered_agrees(view, outcome, agrees, rest)

      :pending ->
        answered_agrees(view, outcome, agrees, rest)

      other ->
        :erlang.error({:not_an_outcome, {mod, fun}, caller, other})
    end
  end

  @doc """
  For `cover:`: a caller's outcome is `:unknown` and `agrees` is true of
  the view, that caller and `answer`
  (`GlaPlus.Laws.covers_unanswered/4`).
  """
  @spec covers_unanswered(view(), term(), term(), [term()], term()) :: boolean()
  def covers_unanswered(_view, _outcome, _agrees, [], _answer), do: false

  def covers_unanswered(view, {mod, fun} = outcome, agrees, [caller | rest], answer) do
    (apply(mod, fun, [view, caller]) == :unknown and agrees?(view, agrees, caller, answer)) or
      covers_unanswered(view, outcome, agrees, rest, answer)
  end

  # (as a predicate of at_most_one: anything but true or false is an
  # error of the law)
  defp agrees?(view, {mod, fun}, caller, answer) do
    case apply(mod, fun, [view, caller, answer]) do
      true -> true
      false -> false
      other -> :erlang.error({:not_a_boolean, {mod, fun}, caller, other})
    end
  end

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

  @doc "A kept client has released the selected resources as soon as it returns."
  @spec cleanup_on_return(view(), atom(), [atom()]) :: boolean()
  def cleanup_on_return(view, name, resources) do
    view.alive[name] and
      case view.result[name] do
        :running -> not view.finished
        {:ok, _} -> resources?(view, name, resources, false)
        _ -> false
      end
  end

  @doc "Each selected resource is in use in this state."
  @spec resources_in_use(view(), atom(), [atom()]) :: boolean()
  def resources_in_use(view, name, resources) do
    view.alive[name] and resources?(view, name, resources, true)
  end

  defp resources?(_view, _name, [], _present), do: true

  defp resources?(view, name, [resource | rest], present) do
    in_use =
      case resource do
        :monitors -> view.gla_monitors[name]
        :timers -> view.gla_timers[name]
        :workers -> not live_workers(view, 0, 0, 0)
      end

    in_use == present and resources?(view, name, rest, present)
  end

  @doc """
  Every living process that was started during the run is a child of one
  of the owners, an owner itself or one of `keep`, and no owner has a child
  that is dead (`GlaPlus.Laws.no_orphan_workers/3`).
  """
  @spec no_orphan_workers(view(), term(), instances(), term(), :busy | :none, mode()) :: boolean()
  def no_orphan_workers(view, children, instances, keep, grace, mode),
    do: orphans(view, children, instances, keep, grace, mode) == []

  @doc false
  # What no_orphan_workers/6 finds: {:orphan, worker} and {:dead_child,
  # owner, child}. The model prints it for the reason of a counterexample.
  def orphans(view, children, instances, keep, grace, mode) do
    seen = up(view, instances)

    if applies?(view, seen, mode) do
      {owners, rows} = owned(view, children, seen, [], [])

      if grace == :busy and any_member?(owners, view.gla_busy) do
        []
      else
        known = owners ++ child_pids(rows) ++ kept_pids(view, keep)
        dead_children(view, rows) ++ unknown(view.started, known)
      end
    else
      []
    end
  end

  @doc "For `cover:`: an owner has a living child that was started during the run (`GlaPlus.Laws.covers_workers/2`)."
  @spec covers_workers(view(), term(), instances()) :: boolean()
  def covers_workers(view, children, instances) do
    {_owners, rows} = owned(view, children, up(view, instances), [], [])
    any_started?(view.started, child_pids(rows))
  end

  # {the owners' pids, [{owner, child}]}
  defp owned(_view, _children, [], owners, rows), do: {owners, rows}

  defp owned(view, children, [{node, instance} | rest], owners, rows) do
    pid = owner_pid(view, node, instance)
    mine = if is_pid(pid), do: [pid], else: []

    {owners, rows} =
      cond do
        # (view.state keeps the last state of a server that is dead, and its
        # tables can have an heir: it lists, restarts and stops nobody)
        is_pid(pid) and not alive?(view, pid) ->
          {mine ++ owners, rows}

        children == :supervisor ->
          supervised(view, mine, owners, rows)

        true ->
          {mod, fun} = children
          found = child_list(view, children, instance, apply(mod, fun, [view, instance]))
          {mine ++ owners, rows_of(instance, found) ++ rows}
      end

    owned(view, children, rest, owners, rows)
  end

  # a process of the scenario, or a name that was registered during the run
  # (on the node the instance is listed under, or as {name, node})
  defp owner_pid(view, node, instance) do
    case view.pids do
      %{^instance => pid} ->
        pid

      _ ->
        registered = view.registered

        case registered do
          %{^instance => pid} -> pid
          %{{^instance, ^node} => pid} -> pid
          _ -> instance
        end
    end
  end

  # Supervisors, and the supervisors among their children.
  defp supervised(_view, [], owners, rows), do: {owners, rows}

  defp supervised(view, [pid | rest], owners, rows) do
    if :lists.member(pid, owners) do
      supervised(view, rest, owners, rows)
    else
      found = sup_children(Map.get(view.states, pid), pid)
      below = for child <- found, supervisor?(Map.get(view.states, child)), do: child
      supervised(view, below ++ rest, [pid | owners], rows_of(pid, found) ++ rows)
    end
  end

  defp supervisor?(%{__struct__: DynamicSupervisor}), do: true

  defp supervisor?(state) when is_tuple(state),
    do: tuple_size(state) >= 10 and elem(state, 0) == :state and strategy?(elem(state, 2))

  defp supervisor?(_state), do: false

  defp strategy?(strategy),
    do: :lists.member(strategy, [:one_for_one, :one_for_all, :rest_for_one, :simple_one_for_one])

  # (nil: not started, still in init/1, or dead)
  defp sup_children(nil, _owner), do: []

  defp sup_children(%{__struct__: DynamicSupervisor, children: children}, _owner),
    do: running(Map.to_list(children))

  defp sup_children(state, owner) do
    cond do
      not supervisor?(state) -> :erlang.error({:not_a_supervisor, owner})
      elem(state, 2) == :simple_one_for_one -> only_pids(Map.keys(elem(elem(state, 4), 1)))
      true -> only_pids(records(Map.values(elem(elem(state, 3), 1))))
    end
  end

  # (a child that waits for its restart is kept under its old pid)
  defp running([]), do: []
  defp running([{_pid, {:restarting, _child}} | rest]), do: running(rest)
  defp running([{pid, _child} | rest]), do: [pid | running(rest)]

  # (a child without a process has :undefined, or {:restarting, pid})
  defp only_pids([]), do: []
  defp only_pids([one | rest]) when is_pid(one), do: [one | only_pids(rest)]
  defp only_pids([_one | rest]), do: only_pids(rest)

  defp records([]), do: []
  defp records([child | rest]), do: [elem(child, 1) | records(rest)]

  defp child_list(view, fun, instance, list) when is_list(list),
    do: pids_of(view, fun, instance, list)

  defp child_list(_view, fun, instance, other),
    do: :erlang.error({:not_a_list, fun, instance, other})

  defp pids_of(_view, _fun, _instance, []), do: []

  defp pids_of(view, fun, instance, [one | rest]) do
    pid = pid_of(view, one)
    if not is_pid(pid), do: :erlang.error({:not_a_process, fun, instance, one})
    [pid | pids_of(view, fun, instance, rest)]
  end

  defp kept_pids(_view, nil), do: []

  defp kept_pids(view, {mod, fun} = keep),
    do: child_list(view, keep, nil, apply(mod, fun, [view]))

  defp rows_of(_owner, []), do: []
  defp rows_of(owner, [pid | rest]), do: [{owner, pid} | rows_of(owner, rest)]

  defp child_pids([]), do: []
  defp child_pids([{_owner, pid} | rest]), do: [pid | child_pids(rest)]

  defp dead_children(_view, []), do: []

  defp dead_children(view, [{owner, pid} | rest]) do
    if alive?(view, pid),
      do: dead_children(view, rest),
      else: [{:dead_child, owner, pid} | dead_children(view, rest)]
  end

  defp unknown([], _known), do: []

  defp unknown([{pid, alive} | rest], known) do
    if alive and not :lists.member(pid, known),
      do: [{:orphan, pid} | unknown(rest, known)],
      else: unknown(rest, known)
  end

  defp any_started?([], _pids), do: false

  defp any_started?([{pid, alive} | rest], pids),
    do: (alive and :lists.member(pid, pids)) or any_started?(rest, pids)

  defp any_member?([], _all), do: false
  defp any_member?([one | rest], all), do: :lists.member(one, all) or any_member?(rest, all)

  @doc """
  What each watcher was told, applied to the snapshot it got, is the
  membership, and no notification contradicts those before it
  (`GlaPlus.Laws.membership_consistent/4`).
  """
  @spec membership_consistent(view(), term(), term(), instances(), term(), boolean(), term()) ::
          boolean()
  def membership_consistent(view, news, members, watchers, ordered, repeats, mode),
    do: misfits(view, news, members, watchers, ordered, repeats, mode) == []

  @doc false
  # What membership_consistent/7 finds, the watcher second in each. The model
  # prints it for the reason of a counterexample. `n` is a notification,
  # counted from 1; 0 is the snapshot.
  #
  #   {:joined_twice, watcher, n, member}   joined, and it was in
  #   {:never_in, watcher, n, member}       left, and it was not in
  #   {:unknown, watcher, n, member}        a member that the watcher does not
  #                                         have; n: the one that took it out
  #   {:stale, watcher, n, member}          the watcher has it, and it is no
  #                                         member; n: the one that put it in
  #   {:order, watcher, has, members}       the same members in another order
  def misfits(view, news, members, watchers, ordered, repeats, mode) do
    seen = up(view, watchers)
    misfits_of(view, news, members, seen, ordered, repeats, settled?(view, mode))
  end

  @doc false
  # What membership_consistent/7 could compare in a state: `:compared`, a
  # watcher's snapshot with a membership, or what was missing for that. It
  # asks the functions for nothing that the law does not ask them for.
  @spec membership_compared(view(), term(), term(), instances(), term(), boolean(), term()) ::
          :compared | :no_members | :no_news | :unsettled | :down
  def membership_compared(view, news, members, watchers, _ordered, _repeats, mode) do
    if settled?(view, mode),
      do: furthest(view, news, members, up(view, watchers), :down),
      else: :unsettled
  end

  defp furthest(_view, _news, _members, [], found), do: found

  defp furthest(view, news, members, [{_node, watcher} | rest], found) do
    cond do
      news_of(view, news, watcher) == nil ->
        furthest(view, news, members, rest, if(found == :down, do: :no_news, else: found))

      membership(view, members, watcher) == nil ->
        furthest(view, news, members, rest, :no_members)

      true ->
        :compared
    end
  end

  @doc "For `cover:`: a watcher was told something after its snapshot, and is compared with the membership (`GlaPlus.Laws.covers_membership/4`)."
  @spec covers_membership(view(), term(), term(), instances(), term()) :: boolean()
  def covers_membership(view, news, members, watchers, mode),
    do: settled?(view, mode) and any_told?(view, news, members, up(view, watchers))

  defp settled?(view, :settled), do: view.gla_settled

  defp settled?(view, {mod, fun}) do
    case apply(mod, fun, [view]) do
      true -> true
      false -> false
      other -> :erlang.error({:not_a_boolean, {mod, fun}, other})
    end
  end

  defp any_told?(_view, _news, _members, []), do: false

  defp any_told?(view, news, members, [{_node, watcher} | rest]) do
    case news_of(view, news, watcher) do
      {_snapshot, [_ | _]} -> membership(view, members, watcher) != nil
      _ -> false
    end or any_told?(view, news, members, rest)
  end

  defp news_of(view, {mod, fun}, watcher) do
    case apply(mod, fun, [view, watcher]) do
      nil -> nil
      {first, told} = news when is_list(first) and is_list(told) -> news
      other -> :erlang.error({:not_a_snapshot_and_history, {mod, fun}, watcher, other})
    end
  end

  defp membership(view, {mod, fun}, watcher) do
    case apply(mod, fun, [view, watcher]) do
      nil -> nil
      list when is_list(list) -> list
      other -> :erlang.error({:not_a_list, {mod, fun}, watcher, other})
    end
  end

  defp misfits_of(_view, _news, _members, [], _ordered, _repeats, _settled), do: []

  defp misfits_of(view, news, members, [{_node, watcher} | rest], ordered, repeats, settled) do
    found =
      case news_of(view, news, watcher) do
        nil ->
          []

        {first, told} ->
          case fold_news([{:snapshot, first} | told], 0, [], ordered, repeats) do
            {:has, has} when settled ->
              compared(
                watcher,
                [{:snapshot, first} | told],
                has,
                membership(view, members, watcher),
                ordered
              )

            {:has, _has} ->
              []

            {what, n, member} ->
              [{what, watcher, n, member}]
          end
      end

    found ++ misfits_of(view, news, members, rest, ordered, repeats, settled)
  end

  # {:has, members}, or the first notification that contradicts what the
  # watcher had before it
  defp fold_news([], _n, has, _ordered, _repeats), do: {:has, has}

  defp fold_news([{:snapshot, all} | rest], n, _has, ordered, repeats) when is_list(all) do
    case if(repeats, do: [], else: twice(all, [])) do
      [] -> fold_news(rest, n + 1, all, ordered, repeats)
      [member | _] -> {:joined_twice, n, member}
    end
  end

  defp fold_news([{:join, new} | rest], n, has, ordered, repeats) when is_list(new) do
    case if(repeats, do: [], else: twice(new, has)) do
      [] when ordered == :newest_first -> fold_news(rest, n + 1, new ++ has, ordered, repeats)
      [] -> fold_news(rest, n + 1, has ++ new, ordered, repeats)
      [member | _] -> {:joined_twice, n, member}
    end
  end

  defp fold_news([{:leave, gone} | rest], n, has, ordered, repeats) when is_list(gone) do
    case gone -- has do
      [] -> fold_news(rest, n + 1, has -- gone, ordered, repeats)
      [member | _] -> {:never_in, n, member}
    end
  end

  defp fold_news([other | _], _n, _has, _ordered, _repeats),
    do: :erlang.error({:bad_notification, other})

  # the first of a list that is in `has` or before it in the list
  defp twice([], _has), do: []

  defp twice([one | rest], has),
    do: if(:lists.member(one, has), do: [one], else: twice(rest, [one | has]))

  # (nil: nobody has read the membership)
  defp compared(_watcher, _told, _has, nil, _ordered), do: []

  defp compared(watcher, told, has, members, ordered) do
    case {members -- has, has -- members} do
      {[], []} when ordered == false or has == members ->
        []

      {[], []} ->
        [{:order, watcher, has, members}]

      {unknown, stale} ->
        last_told(:unknown, watcher, told, unknown) ++ last_told(:stale, watcher, told, stale)
    end
  end

  defp last_told(_what, _watcher, _told, []), do: []

  defp last_told(what, watcher, told, [one | rest]),
    do: [
      {what, watcher, last_with(told, one, 0, nil), one} | last_told(what, watcher, told, rest)
    ]

  # the last notification about a member, nil if there is none (a new
  # snapshot is about everybody)
  defp last_with([], _one, _n, found), do: found

  defp last_with([{:snapshot, all} | rest], one, n, _found),
    do: last_with(rest, one, n + 1, if(:lists.member(one, all), do: n, else: nil))

  defp last_with([{_what, some} | rest], one, n, found),
    do: last_with(rest, one, n + 1, if(:lists.member(one, some), do: n, else: found))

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
