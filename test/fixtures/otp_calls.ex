defmodule Fix.OtpCalls do
  def wrong(view, expected), do: view.result.alice != {:ok, expected}

  def idle(_), do: :ok
  def report, do: node()
  def fail, do: exit(:boom)
  def reject, do: throw(:rejected)
  def tell(pid), do: send(pid, {:here, self(), node()})

  def receive_cast(peer) do
    Process.register(self(), :sink)
    send(peer, :ready)
    receive do: ({:"$gen_cast", msg} -> msg)
  end

  def erl_abcast(peer) do
    receive do: (:ready -> :ok)
    :gen_server.abcast([node(peer)], :sink, :hi)
  end

  def abcast(peer) do
    receive do: (:ready -> :ok)
    GenServer.abcast([node(peer)], :sink, :hi)
  end

  def rpc(peer), do: :rpc.call(node(peer), __MODULE__, :report, [])
  def rpc_exit(peer), do: :rpc.call(node(peer), __MODULE__, :fail, [])
  def rpc_throw(peer), do: :rpc.call(node(peer), __MODULE__, :reject, [])
  def rpc_multi(peer), do: :rpc.multicall([node(), node(peer)], __MODULE__, :report, [])

  def rpc_async(peer) do
    first = :rpc.async_call(node(peer), __MODULE__, :report, [])
    second = :rpc.async_call(node(peer), __MODULE__, :fail, [])
    {:rpc.yield(first), :rpc.nb_yield(second, :infinity)}
  end

  def rpc_cast(peer) do
    true = :rpc.cast(node(peer), __MODULE__, :tell, [self()])
    receive do: ({:here, _, site} -> site)
  end

  def remote(peer) do
    caller = self()
    pid = Node.spawn(node(peer), fn -> tell(caller) end)
    receive do: ({:here, ^pid, site} -> site)
  end

  def remote_mfa(peer) do
    pid = Node.spawn(node(peer), __MODULE__, :tell, [self()])
    receive do: ({:here, ^pid, site} -> site)
  end

  def collection(peer) do
    empty = :erpc.reqids_new()
    id = :erpc.send_request(node(peer), __MODULE__, :report, [])
    col = :erpc.reqids_add(id, :remote, empty)
    [{^id, :remote}] = :erpc.reqids_to_list(col)
    col = :erpc.send_request(node(), __MODULE__, :report, [], :local, col)
    {first, tag, rest} = :erpc.receive_response(col, :infinity, true)
    {{:response, second}, tag2, done} = :erpc.wait_response(rest, :infinity, true)
    {:erpc.reqids_size(col), %{tag => first, tag2 => second}, :erpc.wait_response(done, 0, true)}
  end

  def checked(peer) do
    col = :erpc.send_request(node(peer), fn -> node() end, :site, :erpc.reqids_new())
    :no_response = :erpc.check_response(:other, col, true)
    msg = receive do: (x -> x)
    {{:response, result}, :site, ^col} = :erpc.check_response(msg, col, false)
    result
  end

  def cut(peer) do
    Node.disconnect(node(peer))
    remote(peer)
  end

  def halt(peer) do
    remote(peer)
    GlaPlus.Node.stop(node(peer))
  end

  def forget_failure(peer) do
    :ok = :rpc.call(node(peer), __MODULE__, :fail, [])
  end

  def timeout(peer) do
    col = :erpc.send_request(node(peer), fn -> receive do: (:never -> :ok) end, :blocked, %{})
    :no_response = :erpc.wait_response(col, 0, true)
    :erpc.receive_response(col, 0, true)
  catch
    :error, {:erpc, :timeout} -> :timeout
  end

  def rejected(peer) do
    col = :erpc.send_request(node(peer), __MODULE__, :reject, [], :label, :erpc.reqids_new())
    :erpc.receive_response(col, :infinity, true)
  catch
    :throw, {reason, label, rest} -> {reason, label, :erpc.reqids_size(rest)}
  end
end
