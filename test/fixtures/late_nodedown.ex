# For real nodes only (Fix.Plan.late_*_challenger/1,
# Fix.ThreeNodes.late_challenger/2 and kept_challenger/2, Fix.HlTwo).
defmodule Fix.LateNodedown do
  @moduledoc false
  # A name server that hears late that a node is gone. When a connection
  # ends, a node's name server gets a DOWN for each global name of the
  # other node, and then a nodedown. A registration can come between the
  # two: the name is free, and the name server still knows the node and
  # says so to the registrar, which then registers on that node as well.
  # How long that lasts is up to the machine: with many monitors over the
  # connection it is some milliseconds, or nothing (step 211).
  #
  # Here the nodedown is held until the registrar has asked. Another
  # process hears of that node in the name server's place. When the name
  # server has got the registrar's question, the registrar is stopped, the
  # name server is given the nodedown and hears of nodes itself again, and
  # the registrar goes on: it makes the new connection, whose nodeup and
  # messages so come after the nodedown, as they always do. Real nodes gave
  # this order by themselves as well, with 300,000 monitors and more.
  #
  # A third node (`reporter`) that is told of the lost connection passes
  # that on, and the name server forgets the node for this as well. The
  # reporter's name server is suspended for the same time: it is slow.

  @opts %{connection_id: true}

  # No registration may be under way: the registrar's next question is the
  # one that is awaited, and a suspended name server answers nobody.
  def hold(gone, reporter \\ nil) do
    me = self()
    keeper = spawn(fn -> keep(me, gone, reporter) end)
    receive do: ({^keeper, :ready} -> keeper)
  end

  # Was the nodedown held until the registrar had asked? (false: it has not)
  def hit?(keeper) do
    send(keeper, {:hit?, self()})
    receive do: ({^keeper, hit} -> hit)
  end

  defp keep(me, gone, reporter) do
    server = Process.whereis(:global_name_server)
    registrar = registrar(server)
    :ok = :net_kernel.monitor_nodes(true, @opts)
    hears(server, false)
    if reporter, do: :ok = :sys.suspend({:global_name_server, reporter})
    :erlang.trace(server, true, [:receive])
    send(me, {self(), :ready})
    until_asked(server, registrar, gone)

    true = :erlang.suspend_process(registrar)
    :erlang.trace(server, false, [:receive])
    nodedown = receive do: ({:nodedown, ^gone, _} = news -> news)
    send(server, nodedown)
    hears(server, true)
    :ok = :net_kernel.monitor_nodes(false, @opts)
    if reporter, do: :ok = :sys.resume({:global_name_server, reporter})
    true = :erlang.resume_process(registrar)
    receive do: ({:hit?, from} -> send(from, {self(), true}))
  end

  defp until_asked(server, registrar, gone) do
    receive do
      {:trace, _, :receive, {:"$gen_call", {^registrar, _}, :get_known}} ->
        :ok

      # (what is about another node is not held)
      {change, node, _} = news when change in [:nodedown, :nodeup] and node != gone ->
        send(server, news)
        until_asked(server, registrar, gone)

      {:hit?, from} ->
        send(from, {self(), false})
        until_asked(server, registrar, gone)
    end
  end

  # The name server's own request of its init/1, taken back or made again:
  # the function runs in its process.
  defp hears(server, on) do
    :sys.replace_state(server, fn state ->
      :ok = :net_kernel.monitor_nodes(on, @opts)
      state
    end)
  end

  defp registrar(server) do
    {:links, links} = Process.info(server, :links)

    Enum.find(links, fn p ->
      is_pid(p) and
        Process.info(p, :current_function) ==
          {:current_function, {:global, :loop_the_registrar, 0}}
    end)
  end
end
