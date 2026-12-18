# Group on two nodes: a registration that was taken back while the nodes
# were apart, and the other node's registration of the same key.
#
#   elixir withdrawn_registration.exs                       (group 054b6cc from GitHub)
#   GROUP_PATH=~/group elixir withdrawn_registration.exs    (a local checkout)
#
# Two real nodes (:peer), Group started on each as in its README
# (`{Group, name: :g, shards: 1}`), connected, then disconnected
# (`Node.disconnect/1`). On each node one process, which traps exits.
# While the nodes are apart the left process registers "k"
# (`Group.register/3`) and the right process registers "k" too; then
# the right registration ends, before the nodes are connected again:
#
#   1. by `Group.unregister/2`; the right registration is the later one
#   2. the right process is killed; the right registration is the later
#      one
#   3. by `Group.unregister/2`; the right registration is the earlier
#      one (the left process registers 100 ms after it)
#
# and 1 again, where the left node is repaired from the right node's
# journal or from a snapshot of it:
#
#   4. as 1, with `replicated_oplog_max_entries: 2` on both nodes (the
#      right node's journal has two records, the registration and its
#      end)
#   5. as 4, and after the unregister another process of the right node
#      joins the group "other" and leaves it (`Group.join/3`,
#      `Group.leave/2`): two more records, and the journal keeps two
#   6. as 5, with the default `replicated_oplog_max_entries` (65_536)
#
# Then `Node.connect/1`. Printed: who is registered as "k" on {left,
# right} (`Group.lookup/2`), whose claims of "k" the nodes have
# (`Group.Replica.Data.registry_claims/4`), whether the left process is
# alive and which exit signal it was sent, and what the left shard
# applied of the right node after the heal (a call trace on the left
# node of `Group.Replica.apply_received_replica_records/3` and
# `commit_snapshot_transfer/5`, both private).
#
# Output with group 054b6cc, OTP 28, Elixir 1.21.0-rc.0 (the same in 3
# of 3 runs):
#
#   1. the left process registers; the right one registers later and unregisters
#     answers: left register :ok, right register :ok, right unregister :ok
#     apart:              owner {:left, nil}  claims {[:left], []}  left process: alive, no signal
#     3 s after the heal: owner {nil, nil}  claims {[], []}  left process: alive, signal {:group_registry_conflict, "k", %{tag: :right}}
#     applied on the left: 2 journal records
#   2. the left process registers; the right one registers later and is killed
#     answers: left register :ok, right register :ok, right killed
#     apart:              owner {:left, nil}  claims {[:left], []}  left process: alive, no signal
#     3 s after the heal: owner {nil, nil}  claims {[], []}  left process: alive, signal {:group_registry_conflict, "k", %{tag: :right}}
#     applied on the left: 2 journal records
#   3. the right process registers; the left one registers later; the right one unregisters
#     answers: left register :ok, right register :ok, right unregister :ok
#     apart:              owner {:left, nil}  claims {[:left], []}  left process: alive, no signal
#     3 s after the heal: owner {:left, :left}  claims {[:left], [:left]}  left process: alive, no signal
#     applied on the left: 2 journal records
#   4. as 1, with replicated_oplog_max_entries: 2 on both nodes
#     answers: left register :ok, right register :ok, right unregister :ok
#     apart:              owner {:left, nil}  claims {[:left], []}  left process: alive, no signal
#     3 s after the heal: owner {nil, nil}  claims {[], []}  left process: alive, signal {:group_registry_conflict, "k", %{tag: :right}}
#     applied on the left: 2 journal records
#   5. as 4, and then another process of the right node joins and leaves the group "other"
#     answers: left register :ok, right register :ok, right unregister :ok, other join :ok, other leave :ok
#     apart:              owner {:left, nil}  claims {[:left], []}  left process: alive, no signal
#     3 s after the heal: owner {:left, :left}  claims {[:left], [:left]}  left process: alive, no signal
#     applied on the left: a snapshot
#   6. as 5, with the default replicated_oplog_max_entries
#     answers: left register :ok, right register :ok, right unregister :ok, other join :ok, other leave :ok
#     apart:              owner {:left, nil}  claims {[:left], []}  left process: alive, no signal
#     3 s after the heal: owner {nil, nil}  claims {[], []}  left process: alive, signal {:group_registry_conflict, "k", %{tag: :right}}
#     applied on the left: 4 journal records
#
# In 1 and 2 nobody is registered as "k" on either node after the heal,
# no claim of "k" is left, and the left process, whose registration was
# the only one when the nodes were connected, was sent
# `{:group_registry_conflict, "k", meta}` with the metadata of the
# registration that had ended. A process that does not trap exits ends
# with that signal. In 3, where the registration that ended was the
# earlier one, the left process keeps "k".
#
# 4 is 1. In 5 the left process keeps "k" on both nodes and is sent
# nothing: the left shard was sent a snapshot of the right node, which
# has no registration of "k", where in 4 it was sent the two records.
# The steps of 4 and 5 differ in a join and a leave of another group by
# another process; with a journal that keeps them all (6) the outcome
# is that of 1 again. So whether the left process loses "k" in these
# runs goes with how the left node is repaired, and that with how many
# records the right node wrote while the nodes were apart and how many
# its journal keeps.
#
# Where this seems to come from (read from the source, not traced
# beyond the two functions above):
# `apply_received_replica_records/3` (lib/group/replica.ex:4836) applies
# the records of the other node's journal one by one, and
# `apply_received_registry_claims/4` (:4955) reconciles the key after
# each record (`reconcile_registry_projection/5`, :6030). The record of
# the right registration is reconciled against the left claim, which is
# the earlier one and is retired, before the record of the unregister
# (or of the death) that follows it in the same journal is applied. A
# peer whose next record is below what the journal keeps is sent a
# snapshot (`replica_repair/4`, :5068; README, "a peer behind the
# retained floor receives an exact snapshot"), and
# `commit_snapshot_transfer/5` (:4640) reconciles against the claims
# the snapshot has, where the registration that ended is not.

deps =
  case System.get_env("GROUP_PATH") do
    nil -> [{:group, github: "phoenixframework/group", ref: "054b6cc"}]
    path -> [{:group, path: Path.expand(path)}]
  end

Mix.install(deps)

defmodule Repro do
  @on_peer ~S"""
  defmodule Repro.Node do
    def start(opts) do
      Logger.configure(level: :none)
      spec = {Group, [name: :g, shards: 1, log: false] ++ opts}
      {:ok, sup} = Supervisor.start_link([spec], strategy: :one_for_one)
      # (the caller is a short-lived process of :peer.call)
      Process.unlink(sup)
      :ok
    end

    # How the node is repaired after the heal: a call trace of the two
    # functions of Group.Replica that apply what the other node sent,
    # records of its journal or an exact snapshot.
    def trace do
      parent = self()

      pid =
        spawn(fn ->
          send(parent, :up)
          tracer([])
        end)

      receive do: (:up -> :ok)
      :persistent_term.put(:tracer, pid)
      :erlang.trace_pattern({Group.Replica, :apply_received_replica_records, 3}, true, [:local])
      :erlang.trace_pattern({Group.Replica, :commit_snapshot_transfer, 5}, true, [:local])
      :erlang.trace(:processes, true, [:call, {:tracer, pid}])
      :ok
    end

    defp tracer(seen) do
      receive do
        {:trace, _pid, :call, {_, :apply_received_replica_records, [_, _, records]}} ->
          tracer(seen ++ ["#{length(records)} journal records"])

        {:trace, _pid, :call, {_, :commit_snapshot_transfer, _}} ->
          tracer(seen ++ ["a snapshot"])

        {:traced, from} ->
          send(from, {:traced, seen})
          tracer(seen)
      end
    end

    def traced do
      send(:persistent_term.get(:tracer), {:traced, self()})
      receive do: ({:traced, seen} -> Enum.join(seen, ", "))
    end

    # a process that traps exits and does what it is told; `tag` is the
    # metadata of its registration
    def member(tag) do
      parent = self()

      pid =
        spawn(fn ->
          Process.flag(:trap_exit, true)
          send(parent, :up)
          loop(tag)
        end)

      receive do: (:up -> :ok)
      :persistent_term.put({:member, tag}, pid)
      :ok
    end

    def tell(tag, what) do
      pid = :persistent_term.get({:member, tag})
      send(pid, {what, self()})

      receive do
        {:done, answer} -> answer
      after
        5_000 -> :timeout
      end
    end

    def kill(tag) do
      pid = :persistent_term.get({:member, tag})
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      receive do: ({:DOWN, ^ref, _, _, _} -> :killed)
    end

    defp loop(tag) do
      receive do
        {:register, from} -> send(from, {:done, Group.register(:g, "k", %{tag: tag})})
        {:unregister, from} -> send(from, {:done, Group.unregister(:g, "k")})
        {:join, from} -> send(from, {:done, Group.join(:g, "other", %{})})
        {:leave, from} -> send(from, {:done, Group.leave(:g, "other")})
        {:EXIT, _from, reason} -> :persistent_term.put({:exit, tag}, reason)
      end

      loop(tag)
    end

    def exit_signal(tag), do: :persistent_term.get({:exit, tag}, nil)
    def alive?(tag), do: Process.alive?(:persistent_term.get({:member, tag}))

    def owner do
      case Group.lookup(:g, "k") do
        nil -> nil
        {_pid, meta} -> meta.tag
      end
    end

    def claims do
      for claim <- Group.Replica.Data.registry_claims(:g, 0, nil, "k"), do: elem(claim, 1).tag
    end
  end
  """

  # Who can connect to the nodes: they listen on this machine only
  # (127.0.0.1), and their cookie is drawn for this run and given to each
  # over its standard input, so that it is in no command line (which
  # other users of the machine can read).
  @local [~c"-kernel", ~c"inet_dist_use_interface", ~c"{127,0,0,1}"]

  def cookie do
    with nil <- :persistent_term.get(:repro_cookie, nil) do
      cookie = String.to_atom("repro_" <> Base.encode16(:crypto.strong_rand_bytes(16)))
      :persistent_term.put(:repro_cookie, cookie)
      cookie
    end
  end

  def peers do
    paths = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])
    id = System.unique_integer([:positive])

    for side <- [:left, :right] do
      {:ok, peer, node} =
        :peer.start(%{
          name: :"group_#{side}#{id}",
          host: ~c"127.0.0.1",
          longnames: true,
          # (the script's own node is no third node of the cluster)
          connection: :standard_io,
          args: paths ++ @local,
          # (an epmd that this starts listens on this machine only, too)
          env: [{~c"ERL_EPMD_ADDRESS", ~c"127.0.0.1"}]
        })

      true = :peer.call(peer, :erlang, :set_cookie, [cookie()])
      {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
      {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:logger])
      {_, _} = :peer.call(peer, Code, :eval_string, [@on_peer])
      {peer, node}
    end
  end

  def on(peer, fun, args \\ []), do: :peer.call(peer, Repro.Node, fun, args)

  def state(l, r) do
    signal =
      case on(l, :exit_signal, [:left]) do
        nil -> "no signal"
        reason -> "signal #{inspect(reason)}"
      end

    alive = if on(l, :alive?, [:left]), do: "alive", else: "dead"

    "owner #{inspect({on(l, :owner), on(r, :owner)})}  " <>
      "claims #{inspect({on(l, :claims), on(r, :claims)})}  left process: #{alive}, #{signal}"
  end

  # `first`: which process registers first (the other one 100 ms later);
  # `ending`: how the right registration ends; `opts`: further options
  # of Group on both nodes; `other`: whether another process of the
  # right node joins and leaves the group "other" after that
  def run(first, ending, opts \\ [], other \\ false) do
    [{l, _nl}, {r, nr}] = peers()
    :ok = on(l, :start, [opts])
    :ok = on(r, :start, [opts])
    true = :peer.call(l, Node, :connect, [nr])
    Process.sleep(1_000)
    true = :peer.call(l, Node, :disconnect, [nr])
    Process.sleep(1_000)
    :ok = on(l, :member, [:left])
    :ok = on(r, :member, [:right])
    :ok = on(r, :member, [:other])
    :ok = on(l, :trace)

    {left, right} =
      case first do
        :left ->
          left = on(l, :tell, [:left, :register])
          Process.sleep(100)
          {left, on(r, :tell, [:right, :register])}

        :right ->
          right = on(r, :tell, [:right, :register])
          Process.sleep(100)
          {on(l, :tell, [:left, :register]), right}
      end

    ended =
      case ending do
        :unregister -> "unregister #{inspect(on(r, :tell, [:right, :unregister]))}"
        :kill -> "#{on(r, :kill, [:right])}"
      end

    churn =
      if other do
        ", other join #{inspect(on(r, :tell, [:other, :join]))}" <>
          ", other leave #{inspect(on(r, :tell, [:other, :leave]))}"
      else
        ""
      end

    Process.sleep(500)

    IO.puts(
      "  answers: left register #{inspect(left)}, right register #{inspect(right)}, " <>
        "right #{ended}#{churn}"
    )

    IO.puts("  apart:              #{state(l, r)}")
    true = :peer.call(l, Node, :connect, [nr])
    Process.sleep(3_000)
    IO.puts("  3 s after the heal: #{state(l, r)}")
    IO.puts("  applied on the left: #{on(l, :traced)}")
    :peer.stop(l)
    :peer.stop(r)
  end
end

IO.puts("1. the left process registers; the right one registers later and unregisters")
Repro.run(:left, :unregister)
IO.puts("2. the left process registers; the right one registers later and is killed")
Repro.run(:left, :kill)
IO.puts("3. the right process registers; the left one registers later; the right one unregisters")
Repro.run(:right, :unregister)
IO.puts("4. as 1, with replicated_oplog_max_entries: 2 on both nodes")
Repro.run(:left, :unregister, replicated_oplog_max_entries: 2)

IO.puts(
  "5. as 4, and then another process of the right node joins and leaves the group \"other\""
)

Repro.run(:left, :unregister, [replicated_oplog_max_entries: 2], true)
IO.puts("6. as 5, with the default replicated_oplog_max_entries")
Repro.run(:left, :unregister, [], true)
