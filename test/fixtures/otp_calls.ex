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

  # arguments OTP takes, or refuses late

  def erl_abcast_no_atom(peer) do
    receive do: (:ready -> :ok)
    caught(fn -> :gen_server.abcast([node(peer), 123], :sink, :hi) end)
  end

  def abcast_no_atom(peer) do
    receive do: (:ready -> :ok)
    caught(fn -> GenServer.abcast([123, node(peer)], :sink, :hi) end)
  end

  def spawn_arity(peer), do: spawn_end(peer, fn x -> x end)
  def spawn_no_function(peer), do: spawn_end(peer, {__MODULE__, :report})
  def spawn_here(_), do: spawn_end(self(), {__MODULE__, :report})
  def spawn_atom(peer), do: caught(fn -> Node.spawn(node(peer), :report) end)

  # (public, so that the compiler does not know the function's arity here:
  # in a private function called with `fn x -> x end` only, the compilers
  # of OTP 27 to 29 drop what comes after the spawn)
  def spawn_end(peer, job) do
    pid = Node.spawn(node(peer), job)
    ref = Process.monitor(pid)
    receive do: ({:DOWN, ^ref, _, ^pid, why} -> {node(pid) == node(peer), short(why)})
  end

  defp short({{kind, {_, []}}, stack}) when is_list(stack), do: kind
  defp short({{kind, _}, stack}) when is_list(stack), do: kind
  defp short({kind, _}), do: kind
  defp short(why), do: why

  def cast_arity(peer) do
    {caught(fn -> :erpc.cast(node(peer), fn x -> x end) end),
     caught(fn -> :erpc.cast(node(), fn x -> x end) end)}
  end

  def cast_no_function(peer), do: caught(fn -> :erpc.cast(node(peer), :report) end)
  def cast_no_node(_), do: caught(fn -> :erpc.cast(123, fn x -> x end) end)

  defp caught(fun) do
    fun.()
  catch
    kind, reason -> {kind, reason}
  end

  # mistakes a check has to find

  # the answers come in any order, not in that of the requests
  def in_order(peer) do
    col = :erpc.send_request(node(peer), __MODULE__, :report, [], :first, :erpc.reqids_new())
    col = :erpc.send_request(node(), __MODULE__, :report, [], :second, col)
    {value, :first, _} = :erpc.receive_response(col, :infinity, true)
    value
  end

  # nobody waits for the name
  def early_abcast(peer), do: GenServer.abcast([node(peer)], :sink, :hi)

  def late_sink(_) do
    Process.register(self(), :sink)
    receive do: ({:"$gen_cast", msg} -> msg)
  end

  # the new process may send later than its parent
  def spawn_then_send(peer) do
    Node.spawn(node(peer), fn -> send(peer, :spawned) end)
    send(peer, :parent)
    :ok
  end

  def two_messages(_) do
    first = receive do: (msg -> msg)
    second = receive do: (msg -> msg)
    {first, second}
  end
end
