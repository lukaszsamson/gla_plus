[src] = System.argv()
true = Code.prepend_path(Path.expand("ebin", src))
:ok = Application.load(:ranch)

for mod <- Application.spec(:ranch, :modules) do
  file = Path.join(src, "src/#{mod}.erl") |> to_charlist()
  {:ok, ^mod, beam} = :compile.file(file, [:binary, :debug_info, :return_errors])
  {:module, ^mod} = :code.load_binary(mod, file, beam)
end

{:ok, _} = Application.ensure_all_started(:ranch)
IO.puts("Ranch #{Application.spec(:ranch, :vsn)} on OTP #{System.otp_release()}")

defmodule Campaign.RanchLoopback do
  @loopback {127, 0, 0, 1}
  @timeout 15_000

  # Ranch calls this in the connection supervisor. Keep the protocol
  # alive until the peer closes the socket or the driver kills us.
  def start_link(ref, transport, driver) do
    {:ok,
     spawn_link(fn ->
       {:ok, socket} = :ranch.handshake(ref)
       {:ok, <<id>>} = transport.recv(socket, 1, @timeout)
       :ok = transport.setopts(socket, active: :once)
       :ok = transport.send(socket, <<id>>)
       send(driver, {ref, id, self()})
       hold(socket, ref, driver)
     end)}
  end

  defp hold(socket, ref, driver) do
    receive do
      {:tcp_closed, ^socket} ->
        :ok

      :remove ->
        :ok = :ranch.remove_connection(ref)
        # A query from the same sender reaches the supervisor after removal.
        active = :ranch.info(ref).active_connections
        send(driver, {ref, :removed, self(), active})
        hold(socket, ref, driver)
    end
  end

  def run(mode) do
    ref = make_ref()

    opts = %{
      num_acceptors: 1,
      num_conns_sups: 1,
      max_connections: 1,
      socket_opts: [ip: @loopback, port: 0]
    }

    {:ok, _} = :ranch.start_listener(ref, :ranch_tcp, opts, __MODULE__, self())

    try do
      {@loopback, port} = :ranch.get_addr(ref)
      [acceptor] = :ranch.procs(ref, :acceptors)
      [{1, sup}] = :ranch_server.get_connections_sups(ref)
      listener = {ref, sup, acceptor}

      first = connect(port, 1)
      owner = admitted(first, ref, 1)
      second = connect(port, 2)
      blocked(listener, second, [owner], 1)

      case mode do
        :close -> close(first, owner)
        :kill -> kill(first, owner)
        :remove -> remove(ref, owner)
      end

      replacement = admitted(second, ref, 2)

      total =
        if mode == :remove do
          # Two live workers, one charged slot. Neither removing the old
          # worker again nor its later death may admit a third worker.
          third = connect(port, 3)
          blocked(listener, third, [owner, replacement], 2)
          1 = remove(ref, owner)
          blocked(listener, third, [owner, replacement], 2)
          kill(first, owner)
          blocked(listener, third, [replacement], 2)
          close(second, replacement)
          final = admitted(third, ref, 3)
          accounted(listener, [final], 3)
          close(third, final)
          3
        else
          accounted(listener, [replacement], 2)
          close(second, replacement)
          2
        end

      accounted(listener, [], total)
      IO.puts("#{mode}: #{total} admitted, #{total} terminated, no active connections")
    after
      :ok = :ranch.stop_listener(ref)
    end
  end

  defp connect(port, id) do
    {:ok, socket} = :gen_tcp.connect(@loopback, port, [:binary, active: false], @timeout)
    :ok = :gen_tcp.send(socket, <<id>>)
    socket
  end

  defp admitted(socket, ref, id) do
    {:ok, <<^id>>} = :gen_tcp.recv(socket, 1, @timeout)

    receive do
      {^ref, ^id, pid} -> pid
    after
      @timeout -> raise "missing protocol process for connection #{id}"
    end
  end

  defp blocked(listener, socket, workers, total) do
    accounted(listener, workers, total)
    {:error, :timeout} = :gen_tcp.recv(socket, 1, 0)
  end

  defp accounted({ref, sup, acceptor}, workers, total) do
    alive = length(workers)
    active = min(1, alive)
    sleeping = if alive == 0, do: [], else: [acceptor]

    # The driver and the supervisor may observe a worker's death in
    # either order. Wait for the supervisor to account for that exit.
    deadline = System.monotonic_time(:millisecond) + @timeout
    await_count(sup, alive, deadline)
    {_, ^active, ^alive, ^sleeping} = :sys.get_state(sup)

    [^acceptor] = :ranch.procs(ref, :acceptors)
    true = Enum.sort(workers) == Enum.sort(:ranch.procs(ref, :connections))
    %{active_connections: ^active, all_connections: ^alive, metrics: metrics} = :ranch.info(ref)
    ^total = Map.fetch!(metrics, {:conns_sup, 1, :accept})
    true = total - alive == Map.fetch!(metrics, {:conns_sup, 1, :terminate})
  end

  defp await_count(sup, expected, deadline) do
    case :sys.get_state(sup) do
      {_, _, ^expected, _} ->
        :ok

      {_, _, n, _} ->
        if System.monotonic_time(:millisecond) >= deadline do
          raise "expected #{expected} children, still #{n}"
        end

        Process.sleep(5)
        await_count(sup, expected, deadline)
    end
  end

  defp remove(ref, owner) do
    send(owner, :remove)

    receive do
      {^ref, :removed, ^owner, n} -> n
    after
      @timeout -> raise "connection did not remove itself"
    end
  end

  defp kill(socket, worker) do
    down(worker, :killed, fn -> Process.exit(worker, :kill) end)
    :ok = :gen_tcp.close(socket)
  end

  defp close(socket, worker) do
    down(worker, :normal, fn -> :gen_tcp.close(socket) end)
  end

  defp down(worker, reason, action) do
    mon = Process.monitor(worker)
    action.()

    receive do
      {:DOWN, ^mon, :process, ^worker, ^reason} -> :ok
      {:DOWN, ^mon, :process, ^worker, other} -> raise "unexpected exit #{inspect(other)}"
    after
      @timeout -> raise "connection did not exit"
    end
  end
end

for mode <- [:close, :kill, :remove], do: Campaign.RanchLoopback.run(mode)
