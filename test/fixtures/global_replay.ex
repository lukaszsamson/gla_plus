defmodule Fix.GlobalReplay do
  def own(bob) do
    :yes = :global.register_name(:leader, self())
    send(bob, :ready)
    receive do: (:done -> :ok)
    :ok = :global.unregister_name(:leader)
    :global.whereis_name(:leader)
  end

  def compete(alice) do
    receive do: (:ready -> :ok)
    :ok = :global.sync()
    claim = :global.register_name(:leader, self())
    owner = :global.whereis_name(:leader)
    names = :global.registered_names()
    send(alice, :done)
    {claim, owner == alice, names}
  end

  def original(bob) do
    :yes = :global.register_name(:worker, self())
    send(bob, :ready)
    receive do: (:replaced -> :global.send(:worker, :job) == bob)
  end

  def replace(alice) do
    receive do: (:ready -> :ok)
    :yes = :global.re_register_name(:worker, self())
    send(alice, :replaced)
    receive do: (:job -> :received)
  end

  def not_received(view), do: view.result.bob != {:ok, :received}
  def race, do: :global.register_name(:single, self())
  def never_wins(view), do: view.result.alice != {:ok, :yes}
  def idle, do: :ok

  def not_shared(view), do: view.result.bob != {:ok, {:no, true, [:leader]}}

  # ---- three nodes: a leaves b and registers, and c reads the name when
  # a has told it
  def tells(bob, carol) do
    true = Node.disconnect(node(bob))
    result = :global.register_name(:n, self())
    send(carol, :go)
    result
  end

  def reads(alice, _bob) do
    receive do: (:go -> :ok)
    :global.whereis_name(:n) == alice
  end

  def not_read(view), do: view.result.carol != {:ok, true}

  # a leaves b and tells c, and is asked to leave c: what it had sent
  # gets there. (c is in its receive until all is over.)
  def told(_alice, _bob) do
    receive do: (:go -> Node.list())
  end

  # the same with a link, a monitor and an exit signal
  def signals(bob, carol) do
    receive do: (:ready -> :ok)
    true = Node.disconnect(node(bob))
    Process.exit(carol, :bye)
    send(carol, :go)
    :sent
  end

  # (sent while connected; it arrives when carol sees nobody any more)
  def tells_late(bob, carol) do
    true = Node.disconnect(node(bob))
    send(carol, :go)
    :sent
  end

  def told_late(_alice, _bob) do
    nodes = Node.list()

    early =
      receive do
        :go -> true
      after
        0 -> false
      end

    {nodes, early, early or receive(do: (:go -> true))}
  end

  # (the process that links ends with the connection only)
  def linked(bob, carol) do
    receive do: (:ready -> :ok)
    true = Node.disconnect(node(bob))

    spawn(fn ->
      Process.link(carol)
      receive do: (:never -> :ok)
    end)

    :sent
  end

  def traps(alice, _bob) do
    Process.flag(:trap_exit, true)
    send(alice, :ready)
    reason = receive do: ({:EXIT, _, reason} -> reason)
    receive do: (:go -> {reason, Node.list()})
  end

  # any other end than this one
  def ends_not(view, who, value), do: view.result[who] != {:ok, value}

  # a cuts b, and all three come apart; when that is over a connects to b,
  # and then to c. (With `clock: :quiet` a timer fires when nothing else
  # goes on.)
  def rejoins(bob, carol) do
    true = Node.disconnect(node(bob))
    rest()
    none = Node.list()
    true = Node.connect(node(bob))
    rest()
    one = Node.list() == [node(bob)]
    true = Node.connect(node(carol))
    {none, one}
  end

  defp rest do
    ref = :erlang.start_timer(2000, self(), :rest)
    receive do: ({:timeout, ^ref, :rest} -> :ok)
  end

  def not_joined(view),
    do: view.result.alice != {:ok, {[], true}} or not view.connected
end
