# Oban.Peers.Global on two nodes: a partition, and what the two peers
# report once the nodes are connected again.
#
#   elixir peers_global_heal.exs                        (Oban main from GitHub)
#   OBAN_PATH=~/oban elixir peers_global_heal.exs       (a local checkout)
#
# Two real nodes (:peer) with a real Oban instance on each. No database
# is used: no queues, no plugins, the PG notifier, a repo module that is
# never called. The peers' own election timers are out of the way (an
# interval of ten minutes); an election is asked for by sending the peer
# the message of its timer, :election.
#
# Output with Oban main (5203d0c, 2.24.2), OTP 28, Elixir 1.21.0-rc.0
# ({left, right} is leader? on the left and on the right node):
#
#   the next election after the heal: left_first
#     connected, left started first: leader?       {true, false}
#     partitioned, an election on each side:       {true, true}
#     connected again, no election yet:            {true, true}
#       locks held on each node:                   {["oban_left@..."], ["oban_right@..."]}
#     after the next election (left_first):        {false, true}
#       locks held on each node:                   {["oban_right@..."], ["oban_right@..."]}
#
#   the next election after the heal: right_first
#     ...
#     after the next election (right_first):       {true, false}
#
#   the next election after the heal: together
#     ...
#     connected again, no election yet:            {true, true}
#     after the next election (together):          {false, false}
#       locks held on each node:                   {[], []}
#     five more elections, together each time:     [false: false, false: false, false: false, false: false, false: false]
#     one more, left then right:                   {true, false}
#
#   both elections at the same time, 10 more runs: %{{false, false} => 10}
#   (another run of the script: {false, false} 9 times, {true, false} once)

deps =
  case System.get_env("OBAN_PATH") do
    nil -> [{:oban, github: "oban-bg/oban"}]
    path -> [{:oban, path: Path.expand(path)}]
  end

Mix.install(deps)

defmodule Repro do
  @on_peer ~S"""
  defmodule Repro.Repo do
    def config, do: []
  end

  defmodule Repro.Node do
    def start do
      {:ok, _} = Application.ensure_all_started(:oban)

      {:ok, pid} =
        Oban.start_link(
          name: Oban,
          repo: Repro.Repo,
          notifier: Oban.Notifiers.PG,
          peer: {Oban.Peers.Global, interval: :timer.minutes(10)},
          plugins: [],
          queues: [],
          stage_interval: :infinity
        )

      Process.unlink(pid)
      :ok
    end

    def peer, do: Oban.Registry.whereis(Oban, Oban.Peer)
    def leader?, do: Oban.Peer.leader?(Oban)

    # the message of the peer's own timer; the call behind it returns
    # once the election has been handled
    def elect do
      send(peer(), :election)
      leader?()
    end

    # the requester ids of the :global locks this node holds
    def locks, do: for({_resource, id, _pids} <- :ets.tab2list(:global_locks), do: id)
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
          name: :"oban_#{side}#{id}",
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
      {_, _} = :peer.call(peer, Code, :eval_string, [@on_peer])
      {peer, node}
    end
  end

  def on(peer, fun), do: :peer.call(peer, Repro.Node, fun, [])
  def both(l, r, fun), do: {on(l, fun), on(r, fun)}

  def wait(fun, tries \\ 400) do
    cond do
      fun.() -> :ok
      tries == 0 -> raise "timeout"
      true -> Process.sleep(25) && wait(fun, tries - 1)
    end
  end

  def connect(l, r, node_r) do
    true = :peer.call(l, Node, :connect, [node_r])
    :ok = :peer.call(l, :global, :sync, [])
    :ok = :peer.call(r, :global, :sync, [])
  end

  def trial(order, print?) do
    [{l, _node_l}, {r, node_r}] = started = peers()
    say = fn label, value -> if print?, do: IO.puts("  #{String.pad_trailing(label, 44)} #{inspect(value)}") end

    try do
      connect(l, r, node_r)
      :ok = on(l, :start)
      :ok = on(r, :start)
      say.("connected, left started first: leader?", both(l, r, :leader?))

      true = :peer.call(l, Node, :disconnect, [node_r])
      # until the right node has noticed and dropped the left one's lock
      wait(fn -> :peer.call(r, Node, :list, []) == [] and on(r, :locks) == [] end)
      say.("partitioned, an election on each side:", both(l, r, :elect))

      connect(l, r, node_r)
      say.("connected again, no election yet:", both(l, r, :leader?))
      say.("  locks held on each node:", both(l, r, :locks))

      result =
        case order do
          :left_first ->
            a = on(l, :elect)
            {a, on(r, :elect)}

          :right_first ->
            b = on(r, :elect)
            {on(l, :elect), b}

          :together ->
            a = Task.async(fn -> on(l, :elect) end)
            b = Task.async(fn -> on(r, :elect) end)
            {Task.await(a), Task.await(b)}
        end

      say.("after the next election (#{order}):", result)
      say.("  locks held on each node:", both(l, r, :locks))

      if result == {false, false} and print? do
        again =
          for _ <- 1..5 do
            a = Task.async(fn -> on(l, :elect) end)
            b = Task.async(fn -> on(r, :elect) end)
            {Task.await(a), Task.await(b)}
          end

        say.("five more elections, together each time:", again)
        a = on(l, :elect)
        say.("one more, left then right:", {a, on(r, :elect)})
      end

      result
    after
      for {peer, _} <- started, do: :peer.stop(peer)
    end
  end
end

IO.puts("Oban #{Application.spec(:oban, :vsn)}, OTP #{System.otp_release()}, Elixir #{System.version()}")
IO.puts("{left, right} below is {leader? on the left node, leader? on the right node}\n")

for order <- [:left_first, :right_first, :together] do
  IO.puts("the next election after the heal: #{order}")
  Repro.trial(order, true)
  IO.puts("")
end

n = 10
results = for _ <- 1..n, do: Repro.trial(:together, false)
IO.puts("both elections at the same time, #{n} more runs: #{inspect(Enum.frequencies(results))}")
