[source] = System.argv()
{:ok, _} = Application.ensure_all_started(:telemetry)
files = Path.wildcard(Path.join(source, "lib/**/*.ex"))
{:ok, modules, _} = Kernel.ParallelCompiler.compile(files, return_diagnostics: true)
true = ThousandIsland in modules

defmodule Handoff.Echo do
  use ThousandIsland.Handler

  defoverridable init: 1

  @impl true
  def init(owner) do
    send(owner, {:started, self()})

    receive do
      :continue -> super(owner)
    after
      10_000 -> {:stop, :missing_continue}
    end
  end

  @impl true
  def handle_data(data, socket, owner) do
    :ok = ThousandIsland.Socket.send(socket, data)
    {:continue, owner}
  end
end

defmodule Handoff do
  import ExUnit.Assertions

  @ip {127, 0, 0, 1}
  @wait 5_000
  @read_timeout 500

  def run(order) do
    {:ok, server} =
      ThousandIsland.start_link(
        port: 0,
        transport_options: [ip: @ip],
        num_acceptors: 1,
        num_connections: 1,
        max_connections_retry_count: 0,
        handler_module: Handoff.Echo,
        handler_options: self(),
        read_timeout: @read_timeout
      )

    try do
      socket = connect(server)
      assert_receive {:started, handler}, @wait
      ref = Process.monitor(handler)

      case order do
        :after_ready ->
          send(handler, :continue)
          echo(socket)
          :ok = ThousandIsland.suspend(server)
          echo(socket)
          assert_receive {:DOWN, ^ref, :process, ^handler, {:shutdown, :read_timeout}}, @wait
          {:error, :closed} = :gen_tcp.recv(socket, 0, @wait)
          :ok = ThousandIsland.resume(server)

        :during_init ->
          :ok = ThousandIsland.suspend(server)
          {:error, :closed} = :gen_tcp.recv(socket, 0, @wait)
          send(handler, :continue)
          {nil, owner} = :sys.get_state(handler)
          assert owner == self()
          :ok = ThousandIsland.resume(server)
          refute_receive {:DOWN, ^ref, :process, ^handler, _}, 2 * @read_timeout
          {:ok, %{active_connections: 1}} = ThousandIsland.info(server)
          {:ok, [^handler]} = ThousandIsland.connection_pids(server)
          {:error, :closed} = :gen_tcp.recv(connect(server), 0, @wait)
          {nil, ^owner} = :sys.get_state(handler)
          :ok = GenServer.stop(handler)
          assert_receive {:DOWN, ^ref, :process, ^handler, :normal}, @wait
      end

      {:ok, %{active_connections: 0}} = ThousandIsland.info(server)
      next = connect(server)
      assert_receive {:started, replacement}, @wait
      send(replacement, :continue)
      echo(next)
      :ok = :gen_tcp.close(next)
      IO.puts("passed #{order}")
    after
      ThousandIsland.stop(server)
    end
  end

  defp connect(server) do
    {:ok, {@ip, port}} = ThousandIsland.listener_info(server)
    {:ok, socket} = :gen_tcp.connect(@ip, port, [:binary, active: false], @wait)
    socket
  end

  defp echo(socket) do
    :ok = :gen_tcp.send(socket, "ok")
    {:ok, "ok"} = :gen_tcp.recv(socket, 2, @wait)
  end
end

Handoff.run(:after_ready)
Handoff.run(:during_init)
