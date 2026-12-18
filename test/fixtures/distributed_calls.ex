defmodule Fix.DistributedCalls.Server do
  use GenServer

  def init(state), do: {:ok, state}

  def handle_call(:where, _, state), do: {:reply, node(), state}

  def handle_call(:later, from, state) do
    GenServer.reply(from, node())
    {:noreply, state}
  end

  def handle_call({:barrier, left, right}, _, state) do
    if node() == left do
      receive do: (:go -> :ok)
    else
      send({:worker, left}, :go)
    end

    {:reply, node() == right, state}
  end

  def handle_call(:wait, {caller, _}, state) do
    receive do: (:go -> :ok)
    send(caller, :done)
    {:reply, :late, state}
  end
end

defmodule Fix.DistributedCalls do
  def not_this(view, who, value), do: view.result[who] != {:ok, value}

  def idle(_), do: :ok
  def park(_), do: receive(do: (:never -> :ok))

  def forced(_) do
    me = self()
    :erpc.call(node(), fn -> self() == me end, %{always_spawn: true})
  end

  def identify(caller, site), do: {node(), node(caller), site, self() == caller}
  def remote(bob), do: :erpc.call(node(bob), __MODULE__, :identify, [self(), node()])
  def local(_), do: :erpc.call(node(), __MODULE__, :identify, [self(), node()])
  def closure(bob), do: :erpc.call(node(bob), fn -> {node(), self() == bob} end)

  def async_request(bob) do
    me = self()

    id =
      :erpc.send_request(node(bob), fn ->
        send(me, {:worker, self()})
        receive do: (:go -> node())
      end)

    :no_response = :erpc.wait_response(id)
    receive do: ({:worker, pid} -> send(pid, :go))
    :erpc.receive_response(id)
  end

  def checked(bob) do
    id = :erpc.send_request(node(bob), __MODULE__, :identify, [self(), node()])
    :no_response = :erpc.check_response(:other, id)
    receive do: (message -> :erpc.check_response(message, id))
  end

  def stopped(bob) do
    id = :erpc.send_request(node(bob), fn -> receive do: (:never -> :ok) end)
    :ok = GlaPlus.Node.stop(node(bob))
    :erpc.receive_response(id)
  catch
    :error, {:erpc, reason} -> reason
  end

  def mixed(bob) do
    here = node()

    :erpc.multicall([here, node(bob)], fn ->
      if node() == here, do: throw(:no), else: :yes
    end)
  end

  def deadline(bob) do
    here = node()

    :erpc.multicall(
      [here, node(bob)],
      fn ->
        if node() == here, do: :yes, else: receive(do: (:never -> :ok))
      end,
      100
    )
  end

  def twice(bob) do
    [ok: first, ok: second] = :erpc.multicall([node(bob), node(bob)], fn -> self() end)
    first != second and node(first) == node(bob) and node(second) == node(bob)
  end

  def many(bob) do
    :erpc.multicall([node(bob), node()], __MODULE__, :identify, [self(), node()])
  end

  def thrown(bob) do
    :erpc.call(node(bob), fn -> throw(:rejected) end)
  catch
    :throw, value -> value
  end

  def raised(bob) do
    :erpc.call(node(bob), fn -> :erlang.error(:broken) end)
  catch
    :error, {:exception, reason, stack} when is_list(stack) -> reason
  end

  def local_worker(_) do
    me = self()
    :erpc.call(node(), fn -> self() == me end, 100)
  end

  def fail(bob) do
    :erpc.call(node(bob), fn -> exit(:failed) end)
  catch
    :exit, {:exception, reason} -> reason
  end

  def apart(bob) do
    true = Node.disconnect(node(bob))
    remote(bob)
  catch
    :error, {:erpc, reason} -> reason
  end

  def cut(bob) do
    site = node()
    :erpc.call(node(bob), fn -> Node.disconnect(site) end)
  catch
    :error, {:erpc, reason} -> reason
  end

  def cast(bob) do
    :ok = :erpc.cast(node(bob), __MODULE__, :report, [self()])
    receive do: ({:ran, site} -> site)
  end

  def report(pid), do: send(pid, {:ran, node()})

  def late(bob) do
    me = self()

    try do
      :erpc.call(
        node(bob),
        fn ->
          send(me, {:worker, self()})
          receive do: (:go -> send(me, :ran))
        end,
        20
      )
    catch
      :error, {:erpc, :timeout} ->
        receive do: ({:worker, pid} -> send(pid, :go))
        receive do: (:ran -> :late)
    end
  end

  def serve(alice) do
    {:ok, pid} = GenServer.start(Fix.DistributedCalls.Server, :ok, name: :worker)
    send(alice, {:ready, pid})
    :ok
  end

  def both(bob) do
    receive do: ({:ready, _} -> :ok)
    {:ok, _} = GenServer.start(Fix.DistributedCalls.Server, :ok, name: :worker)
    GenServer.multi_call([node(bob), node()], :worker, :where)
  end

  def barrier(bob) do
    receive do: ({:ready, _} -> :ok)
    {:ok, _} = GenServer.start(Fix.DistributedCalls.Server, :ok, name: :worker)
    GenServer.multi_call([node(), node(bob)], :worker, {:barrier, node(), node(bob)})
  end

  def reconnect(bob) do
    receive do: ({:ready, _} -> :ok)
    true = Node.disconnect(node(bob))
    GenServer.multi_call([node(bob)], :worker, :where)
  end

  def disconnected(bob) do
    true = Node.disconnect(node(bob))
    GenServer.multi_call([node(bob)], :worker, :where)
  end

  def partial(_bob) do
    receive do: ({:ready, _} -> :ok)
    GenServer.multi_call(:worker, :later)
  end

  def missing(bob), do: :gen_server.multi_call([node(bob)], :absent, :where)

  def timeout(bob) do
    pid = receive do: ({:ready, pid} -> pid)
    result = GenServer.multi_call([node(bob)], :worker, :wait, 20)
    send(pid, :go)
    receive do: (:done -> :ok)
    {result, GenServer.call(pid, :where)}
  end
end
