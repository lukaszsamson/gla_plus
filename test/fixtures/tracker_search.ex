# phoenix_pubsub #148 and #214 as SEARCHES around the UNMODIFIED
# Phoenix.Tracker.State: the scripts of test/fixtures/tracker_148.ex with
# the schedule taken out. What happens next is a GlaPlus.Model.choose/1,
# so the model checker explores every order; on the BEAM the same functions
# run a given order (the choices in the process dictionary, see
# GlaPlus.Model).
defmodule Fix.TrackerSearch do
  alias Phoenix.Tracker.State
  @compile {:no_warn_undefined, [State]}

  @newest %{v: "second"}

  # ---------------------------------------------------------------------
  # #148. Scripted: alice is tracked on a; b hears the first value and
  # nothing after it; a updates the value twice; c joins the cluster.
  # Then three things are on their way to c, and the checker chooses the
  # order in which c merges them:
  #
  #   :delta  a's heartbeat with the last update
  #   :stale  b's answer to c's transfer request (b still has "initial")
  #   :fresh  a's answer to c's transfer request
  #
  # At any point, once, c may also be told to drop the pid (:leave, what a
  # shard does with `State.leave/2` when a pid it is linked to ends), or
  # never (:done after the last merge). A leave that crashes ends the
  # process: nothing here rescues it.
  #
  # Returns {:kept | :left, metas listed for the key on c, rows in c's pid
  # index for the pid, rows in c's value table}, observed after one more
  # transfer from a (so what is wrong then stays wrong).
  def stale do
    alice = self()
    a = State.new({:a, 1}, :s148_a)
    b = State.new({:b, 1}, :s148_b)
    c = State.new({:c, 1}, :s148_c)
    {a, _, _} = State.replica_up(a, b.replica)
    {b, _, _} = State.replica_up(b, a.replica)
    a = State.join(a, alice, "lobby", :alice, %{v: "initial"})
    {b, _, _} = State.merge(b, State.extract(a, b.replica, b.context))
    a = State.reset_delta(a)
    a = State.leave_join(a, alice, "lobby", :alice, %{v: "update1"})
    a = State.reset_delta(a)
    {a, _, _} = State.replica_up(a, c.replica)
    {c, _, _} = State.replica_up(c, a.replica)
    {c, _, _} = State.replica_up(c, b.replica)
    {b, _, _} = State.replica_up(b, c.replica)
    a = State.leave_join(a, alice, "lobby", :alice, @newest)

    {c, left} = deliver(a, b, c, alice, [:delta, :stale, :fresh], :kept)
    # a healthy round afterwards: c asks a once more
    {c, _, _} = State.merge(c, State.extract(a, c.replica, c.context))
    {left, row(c, alice), length(:ets.lookup(c.pids, alice)), length(:ets.tab2list(c.values))}
  end

  defp deliver(_a, _b, c, _alice, [], :left), do: {c, :left}

  defp deliver(a, b, c, alice, pending, left) do
    options =
      pending ++
        if(left == :kept, do: [:leave], else: []) ++ if(pending == [], do: [:done], else: [])

    case GlaPlus.Model.choose(options) do
      :done ->
        {c, left}

      :leave ->
        deliver(a, b, State.leave(c, alice), alice, pending, :left)

      :delta ->
        {c, _, _} = State.merge(c, a.delta)
        deliver(a, b, c, alice, pending -- [:delta], left)

      :stale ->
        {c, _, _} = State.merge(c, State.extract(b, c.replica, c.context))
        deliver(a, b, c, alice, pending -- [:stale], left)

      :fresh ->
        {c, _, _} = State.merge(c, State.extract(a, c.replica, c.context))
        deliver(a, b, c, alice, pending -- [:fresh], left)
    end
  end

  defp row(st, pid),
    do: for({p, meta} <- State.get_by_key(st, "lobby", :alice), p == pid, do: meta)

  # finally: alice is alive and tracked on a with the newest value; unless
  # c was told to drop her, c lists her with it.
  def newest_listed(view) do
    case view.result.c1 do
      {:ok, {:kept, metas, _pid_rows, _value_rows}} -> metas == [@newest]
      _other -> true
    end
  end

  # ---------------------------------------------------------------------
  # #214. The same {topic, pid, key} is added on a and on b with different
  # metadata. Each add travels as a delta to the three other replicas
  # (a's to b, c and d; b's to a, c and d); the checker chooses the order
  # of the six merges.
  #
  # After every merge: two replicas that have received the same adds must
  # list the same metadata. Returns :agree when all six are merged, or, at
  # the first merge after which two such replicas differ,
  # {:disagree, {name, metas}, {name, metas}}.
  @deliveries [:a_to_b, :b_to_a, :a_to_c, :b_to_c, :a_to_d, :b_to_d]

  def add_add do
    pid = self()
    names = [:a, :b, :c, :d]

    states =
      Map.new(names, fn name ->
        st = State.new({name, 1}, table(name))

        st =
          Enum.reduce(names -- [name], st, fn peer, st ->
            elem(State.replica_up(st, {peer, 1}), 0)
          end)

        {name, st}
      end)

    states = %{
      states
      | a: State.join(states.a, pid, "lobby", :alice, %{from: :a}),
        b: State.join(states.b, pid, "lobby", :alice, %{from: :b})
    }

    # which adds each replica has: its own, and those merged
    has = %{a: [:a], b: [:b], c: [], d: []}
    exchange(states, has, @deliveries, pid)
  end

  defp table(:a), do: :s214_a
  defp table(:b), do: :s214_b
  defp table(:c), do: :s214_c
  defp table(:d), do: :s214_d

  defp exchange(_states, _has, [], _pid), do: :agree

  defp exchange(states, has, pending, pid) do
    choice = GlaPlus.Model.choose(pending)
    {from, to} = route(choice)
    {st, _, _} = State.merge(states[to], states[from].delta)
    states = Map.put(states, to, st)
    has = Map.put(has, to, Enum.sort([from | has[to]]))

    case differing(states, has, pid) do
      nil -> exchange(states, has, pending -- [choice], pid)
      {x, y} -> {:disagree, {x, row(states[x], pid)}, {y, row(states[y], pid)}}
    end
  end

  defp route(:a_to_b), do: {:a, :b}
  defp route(:b_to_a), do: {:b, :a}
  defp route(:a_to_c), do: {:a, :c}
  defp route(:b_to_c), do: {:b, :c}
  defp route(:a_to_d), do: {:a, :d}
  defp route(:b_to_d), do: {:b, :d}

  defp differing(states, has, pid) do
    pairs = [{:a, :b}, {:a, :c}, {:a, :d}, {:b, :c}, {:b, :d}, {:c, :d}]

    Enum.find(pairs, fn {x, y} ->
      has[x] == has[y] and row(states[x], pid) != row(states[y], pid)
    end)
  end

  # finally: no two replicas that had received the same adds differed
  def same_updates_agree(view) do
    case view.result.c1 do
      {:ok, {:disagree, _, _}} -> false
      _other -> true
    end
  end

  # observe: what a finished run ended with
  def outcome(view), do: view.result.c1
end
