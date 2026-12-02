# phoenix_pubsub #148 and #214 as scripts around the UNMODIFIED
# Phoenix.Tracker.State: the sequences of the tests in PR #213 and PR #215.
# An observation is {metas listed for the key, rows in the pid index for
# the pid, rows in the value table}.
defmodule Fix.I148 do
  alias Phoenix.Tracker.State
  @compile {:no_warn_undefined, [State]}

  defp row(st, pid),
    do: for({p, meta} <- State.get_by_key(st, "lobby", :alice), p == pid, do: meta)

  defp obs(st, pid),
    do: {row(st, pid), length(:ets.lookup(st.pids, pid)), length(:ets.tab2list(st.values))}

  # the first test of phoenix_pubsub PR #213 (the scenario of issue #148)
  def stale(leave?) do
    alice = self()
    a = State.new({:a, 1}, :i148_a)
    b = State.new({:b, 1}, :i148_b)
    c = State.new({:c, 1}, :i148_c)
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
    a = State.leave_join(a, alice, "lobby", :alice, %{v: "second"})
    {c, _, _} = State.merge(c, a.delta)
    o1 = obs(c, alice)
    {c, _, _} = State.merge(c, State.extract(b, c.replica, c.context))
    o2 = obs(c, alice)

    if leave? do
      # a later leave of that pid on c (what a shard does when the pid ends)
      r =
        try do
          State.leave(c, alice)
          :left
        rescue
          e in MatchError -> {:badmatch, e.term}
        end

      {o1, o2, r}
    else
      {c, _, _} = State.merge(c, State.extract(a, c.replica, c.context))
      {o1, o2, obs(c, alice)}
    end
  end

  # phoenix_pubsub #214: the same {topic, pid, key} added on two replicas;
  # the two others merge the adds in different orders
  def add_add do
    pid = self()
    a = State.new({:a, 1}, :i214_a)
    b = State.new({:b, 1}, :i214_b)
    c = State.new({:c, 1}, :i214_c)
    d = State.new({:d, 1}, :i214_d)
    {c, _, _} = State.replica_up(c, a.replica)
    {c, _, _} = State.replica_up(c, b.replica)
    {d, _, _} = State.replica_up(d, a.replica)
    {d, _, _} = State.replica_up(d, b.replica)
    a = State.join(a, pid, "lobby", :alice, %{from: :a})
    b = State.join(b, pid, "lobby", :alice, %{from: :b})
    {c, _, _} = State.merge(c, a.delta)
    {c, _, _} = State.merge(c, b.delta)
    {d, _, _} = State.merge(d, b.delta)
    {d, _, _} = State.merge(d, a.delta)
    {obs(c, pid), obs(d, pid)}
  end
end
