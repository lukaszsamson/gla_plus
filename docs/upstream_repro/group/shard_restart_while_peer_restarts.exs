# Group on two nodes: the shard of one node is started again by its
# supervisor while the other node's VM is stopped, and the other node
# starts again under its name.
#
#   elixir shard_restart_while_peer_restarts.exs                       (group 054b6cc from GitHub)
#   GROUP_PATH=~/group elixir shard_restart_while_peer_restarts.exs    (a local checkout)
#
# Two real nodes (:peer), Group started on each as in its README
# (`{Group, name: :g, shards: 1}`), connected. A process of the left
# node joins "room"; a process of the right node joins "room" and
# registers "k" (the metadata says whose: :left, :right_old). Then the
# right VM is stopped (`:peer.stop/1`, a halt) and
#
#   1. nothing else happens on the left node
#   2. after that the left shard (`Group.Replica`, :g_replica_0) is
#      killed, and its supervisor starts it again
#   3. the left shard is suspended (`:sys.suspend/1`) before the right
#      VM is stopped, and killed when the left node has no connection
#      any more: the `{:nodedown, right}` it was sent is in the mailbox
#      of the process that is killed, and the shard that is started in
#      its place was never sent one
#   4. as 3, with `replicated_peer_lease_timeout: 4_000` on both nodes
#      (the default is 15_000)
#   5. as 3, and the new right VM makes 100 unique integers
#      (`System.unique_integer([:monotonic, :positive])`) before Group
#      is started on it
#
# Then a VM is started under the right node's name, Group on it, a new
# process joins "room" and registers "k" (:right_new), and the left
# node connects (`Node.connect/1`). Printed: what each node has, as
# {members of "room", who is registered as "k", how many nodes it is
# connected to} for {left, right} (`Group.members/2`, `Group.lookup/2`,
# `Node.list/0`), the integer of the generation the left node has of
# the right one and of the generation the right node gives itself
# (`Group.Replica.Data.remote_generation/2`, `generation/1`), and when
# the two nodes first had the same members and the same owner of "k"
# (looked at every 50 ms).
#
# Output with group 054b6cc, OTP 28, Elixir 1.21.0-rc.0. The times of
# "the same on both" differ from run to run, with how long the new VM
# takes to start: in 3 runs 51 to 61 ms after the link in 1, 2 and 5;
# 11.6 to 14.0 s after the link in 3 and 1.1 to 3.1 s in 4, which was
# 15.1 s and 4.0 s after the left shard started in every run.
# Everything else was the same in 3 of 3 runs (and 1 to 4 in 3 more
# runs before 5 was added):
#
#   1. the right VM stops and starts again
#     before:               {{[:left, :right_old], :right_old, 1}, {[:left, :right_old], :right_old, 1}}  generation of right: left has 2, right has 2
#     right is stopped:     left {[:left], nil, 0}  generation of right: left has nil
#     the same on both:     55 ms after the link
#      1 s after the link:  {{[:left, :right_new], :right_new, 1}, {[:left, :right_new], :right_new, 1}}  generation of right: left has 2, right has 2
#     10 s after the link:  {{[:left, :right_new], :right_new, 1}, {[:left, :right_new], :right_new, 1}}  generation of right: left has 2, right has 2
#     17 s after the link:  {{[:left, :right_new], :right_new, 1}, {[:left, :right_new], :right_new, 1}}  generation of right: left has 2, right has 2
#   2. the right VM stops; then the left shard is killed and started again
#     before:               {{[:left, :right_old], :right_old, 1}, {[:left, :right_old], :right_old, 1}}  generation of right: left has 2, right has 2
#     right is stopped:     left {[:left], nil, 0}  generation of right: left has nil
#     the same on both:     51 ms after the link, 0.7 s after the left shard started
#      1 s after the link:  {{[:left, :right_new], :right_new, 1}, {[:left, :right_new], :right_new, 1}}  generation of right: left has 2, right has 2
#     10 s after the link:  {{[:left, :right_new], :right_new, 1}, {[:left, :right_new], :right_new, 1}}  generation of right: left has 2, right has 2
#     17 s after the link:  {{[:left, :right_new], :right_new, 1}, {[:left, :right_new], :right_new, 1}}  generation of right: left has 2, right has 2
#   3. the left shard is killed with the nodedown in its mailbox, and started again
#     before:               {{[:left, :right_old], :right_old, 1}, {[:left, :right_old], :right_old, 1}}  generation of right: left has 2, right has 2
#     right is stopped:     left {[:left, :right_old], :right_old, 0}  generation of right: left has 2
#      1 s after the link:  {{[:left, :right_old], :right_old, 1}, {[:right_new], :right_new, 1}}  generation of right: left has 2, right has 2
#     10 s after the link:  {{[:left, :right_old], :right_old, 1}, {[:right_new], :right_new, 1}}  generation of right: left has 2, right has 2
#     the same on both:     13996 ms after the link, 15.1 s after the left shard started
#     17 s after the link:  {{[:left, :right_new], :right_new, 1}, {[:left, :right_new], :right_new, 1}}  generation of right: left has 2, right has 2
#   4. as 3, with replicated_peer_lease_timeout: 4_000
#     before:               {{[:left, :right_old], :right_old, 1}, {[:left, :right_old], :right_old, 1}}  generation of right: left has 2, right has 2
#     right is stopped:     left {[:left, :right_old], :right_old, 0}  generation of right: left has 2
#      1 s after the link:  {{[:left, :right_old], :right_old, 1}, {[:right_new], :right_new, 1}}  generation of right: left has 2, right has 2
#     the same on both:     3071 ms after the link, 4.0 s after the left shard started
#     10 s after the link:  {{[:left, :right_new], :right_new, 1}, {[:left, :right_new], :right_new, 1}}  generation of right: left has 2, right has 2
#     17 s after the link:  {{[:left, :right_new], :right_new, 1}, {[:left, :right_new], :right_new, 1}}  generation of right: left has 2, right has 2
#   5. as 3, and the new right VM makes 100 unique integers before Group starts on it
#     before:               {{[:left, :right_old], :right_old, 1}, {[:left, :right_old], :right_old, 1}}  generation of right: left has 2, right has 2
#     right is stopped:     left {[:left, :right_old], :right_old, 0}  generation of right: left has 2
#     the same on both:     51 ms after the link, 0.9 s after the left shard started
#      1 s after the link:  {{[:left, :right_new], :right_new, 1}, {[:left, :right_new], :right_new, 1}}  generation of right: left has 102, right has 102
#     10 s after the link:  {{[:left, :right_new], :right_new, 1}, {[:left, :right_new], :right_new, 1}}  generation of right: left has 102, right has 102
#     17 s after the link:  {{[:left, :right_new], :right_new, 1}, {[:left, :right_new], :right_new, 1}}  generation of right: left has 102, right has 102
#
# In 1 and 2 the two nodes agree at once when the link is made. In 3
# and 4 the left node goes on naming the process of the VM that is gone
# as a member of "room" and as the owner of "k" while it is connected
# to the new VM; the new member and the new registration are not on
# the left node, and the left node's member is not on the right node.
# That lasts until the lease timeout has passed since the left shard
# started; then both agree, with nothing done from outside. It did not
# last longer than that in any run. In 5, where the generation of the
# new VM has a greater integer than the one the left node has (102 and
# 2), they agree at once, as in 2.
#
# How the shard gets there here is a suspension, which is not what a
# running system does; what it stands for is a shard that ends for a
# reason of its own with the `nodedown` not yet taken out of its
# mailbox, or that is not running at that moment.
#
# Where this seems to come from (read from the source, not traced; 5
# was added to see whether the integer is what decides, and it is):
# only the shards subscribe to node events (`:net_kernel.monitor_nodes/1`
# in `Group.Replica.init/1`, lib/group/replica.ex:367; the tables
# belong to `Group.Replica.Data` and stay when a shard is started
# again). A shard that is told `nodedown` purges the node's rows and
# deletes what it has of its generation (:1348). A shard that starts
# finds the peers in the tables and gives each a lease from that
# moment (:418 to :446; the comment there says that peers which are
# gone are purged when it ends); it does not look whether the node is
# connected. The new VM's generation has the integer the old one had
# (`System.unique_integer/1` starts again with the VM,
# lib/group/replica/wire_protocol.ex:8 to :13; 2 and 2 here), so its
# hello is neither the generation the shard has nor a newer one
# (`stale_generation?`, :573) and is dropped until the lease has ended
# (`expire_stale_replica_peers/1`, :3885).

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

    # a process that joins "room" and, when asked to, registers "k";
    # `tag` is the metadata of both
    def member(tag, register?) do
      parent = self()

      spawn(fn ->
        Process.flag(:trap_exit, true)
        joined = Group.join(:g, "room", %{tag: tag})
        registered = if register?, do: Group.register(:g, "k", %{tag: tag})
        send(parent, {:up, {joined, registered}})
        Process.sleep(:infinity)
      end)

      receive do: ({:up, answers} -> answers)
    end

    def shard, do: Process.whereis(Group.Replica.shard_name(:g, 0))
    def suspend, do: :sys.suspend(shard())

    # the shard is killed; back when its supervisor has started another
    # and that one answers (its init/1 is done)
    def kill_shard do
      old = shard()
      ref = Process.monitor(old)
      Process.exit(old, :kill)
      receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
      wait_shard(old)
    end

    defp wait_shard(old) do
      case shard() do
        pid when is_pid(pid) and pid != old ->
          _ = :sys.get_status(pid)
          :ok

        _ ->
          Process.sleep(5)
          wait_shard(old)
      end
    end

    def view do
      members = for {_pid, meta} <- Group.members(:g, "room"), do: meta.tag

      owner =
        case Group.lookup(:g, "k") do
          nil -> nil
          {_pid, meta} -> meta.tag
        end

      {Enum.sort(members), owner, length(Node.list())}
    end

    def generation, do: integer(Group.Replica.Data.generation(:g))
    def generation_of(node), do: integer(Group.Replica.Data.remote_generation(:g, node))

    defp integer({integer, _ref}), do: integer
    defp integer(nil), do: nil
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

  def peer(name) do
    paths = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])

    {:ok, peer, node} =
      :peer.start(%{
        name: name,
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

  def on(peer, fun, args \\ []), do: :peer.call(peer, Repro.Node, fun, args)
  def views(l, r), do: {on(l, :view), on(r, :view)}
  def now, do: System.monotonic_time(:millisecond)

  def wait_until(fun) do
    if not fun.() do
      Process.sleep(10)
      wait_until(fun)
    end
  end

  # `left`: what happens to the left shard around the stop of the right
  # VM; `opts`: further options of Group on both nodes; `integers`: how
  # many unique integers the new right VM makes before Group starts
  def run(left, opts \\ [], integers \\ 0) do
    id = System.unique_integer([:positive])
    {l, _nl} = peer(:"group_left#{id}")
    {r, nr} = peer(:"group_right#{id}")
    :ok = on(l, :start, [opts])
    :ok = on(r, :start, [opts])
    true = :peer.call(l, Node, :connect, [nr])
    Process.sleep(500)
    {:ok, nil} = on(l, :member, [:left, false])
    {:ok, :ok} = on(r, :member, [:right_old, true])
    Process.sleep(1_000)

    IO.puts(
      "  before:               #{inspect(views(l, r))}  generation of right: " <>
        "left has #{inspect(on(l, :generation_of, [nr]))}, right has #{on(r, :generation)}"
    )

    case left do
      :untouched ->
        :peer.stop(r)
        Process.sleep(500)

      :killed_after ->
        :peer.stop(r)
        Process.sleep(500)
        :ok = on(l, :kill_shard)

      :killed_with_nodedown ->
        :ok = on(l, :suspend)
        :peer.stop(r)
        wait_until(fn -> :peer.call(l, Node, :list, []) == [] end)
        Process.sleep(200)
        :ok = on(l, :kill_shard)
    end

    restarted = if left != :untouched, do: now()

    IO.puts(
      "  right is stopped:     left #{inspect(on(l, :view))}  generation of right: " <>
        "left has #{inspect(on(l, :generation_of, [nr]))}"
    )

    {r, ^nr} = peer(:"group_right#{id}")
    for _ <- 1..integers//1, do: :peer.call(r, System, :unique_integer, [[:monotonic, :positive]])
    :ok = on(r, :start, [opts])
    {:ok, :ok} = on(r, :member, [:right_new, true])
    new = on(r, :generation)
    true = :peer.call(l, Node, :connect, [nr])
    linked = now()
    watch(l, r, nr, new, linked, restarted, [1_000, 10_000, 17_000])
    :peer.stop(l)
    :peer.stop(r)
  end

  # the views at the given times after the link, and the first moment
  # (looked at every 50 ms) at which both nodes have the same members
  # and the same owner of "k"
  def watch(l, r, nr, new, linked, restarted, times, agreed \\ nil) do
    {{lm, lo, _}, {rm, ro, _}} = views = views(l, r)
    at = now() - linked

    agreed =
      if agreed == nil and {lm, lo} == {rm, ro} do
        since =
          if restarted,
            do: ", #{round((now() - restarted) / 100) / 10} s after the left shard started",
            else: ""

        IO.puts("  the same on both:     #{at} ms after the link#{since}")
        true
      else
        agreed
      end

    case times do
      [] ->
        :ok

      [time | rest] when at >= time ->
        IO.puts(
          "  #{String.pad_leading("#{div(time, 1000)}", 2)} s after the link:  #{inspect(views)}  generation of right: " <>
            "left has #{inspect(on(l, :generation_of, [nr]))}, right has #{new}"
        )

        watch(l, r, nr, new, linked, restarted, rest, agreed)

      _ ->
        Process.sleep(50)
        watch(l, r, nr, new, linked, restarted, times, agreed)
    end
  end
end

IO.puts("1. the right VM stops and starts again")
Repro.run(:untouched)
IO.puts("2. the right VM stops; then the left shard is killed and started again")
Repro.run(:killed_after)
IO.puts("3. the left shard is killed with the nodedown in its mailbox, and started again")
Repro.run(:killed_with_nodedown)
IO.puts("4. as 3, with replicated_peer_lease_timeout: 4_000")
Repro.run(:killed_with_nodedown, replicated_peer_lease_timeout: 4_000)
IO.puts("5. as 3, and the new right VM makes 100 unique integers before Group starts on it")
Repro.run(:killed_with_nodedown, [], 100)
