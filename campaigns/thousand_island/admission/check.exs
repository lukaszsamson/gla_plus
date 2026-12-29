[source] = System.argv()
{:ok, _} = Application.ensure_all_started(:telemetry)
files = Path.wildcard(Path.join(source, "lib/**/*.ex"))
{:ok, modules, _} = Kernel.ParallelCompiler.compile(files, return_diagnostics: true)
true = ThousandIsland in modules

IO.puts(
  "Elixir #{System.version()} on OTP #{System.otp_release()}, telemetry #{Application.spec(:telemetry, :vsn)}"
)

defmodule Admission.Echo do
  use ThousandIsland.Handler

  # Count actual init calls independently of supervisor start attempts.
  defoverridable init: 1

  @impl true
  def init({attempts, failure} = opts) do
    case {:atomics.add_get(attempts, 1, 1), failure} do
      {n, :exhaust} when n <= 3 -> {:stop, :max_children}
      {1, :ignore} -> :ignore
      {1, {:stop, _} = stop} -> stop
      _ -> super(opts)
    end
  end

  @impl true
  def handle_data(data, socket, state) do
    :ok = ThousandIsland.Socket.send(socket, data)
    {:continue, state}
  end
end

defmodule Admission do
  import ExUnit.Assertions

  @ip {127, 0, 0, 1}
  @timeout 15_000
  @event [:thousand_island, :acceptor, :spawn_error]
  @start_child {DynamicSupervisor, :start_child, 2}

  def run(mode) do
    attempts = :atomics.new(1, [])
    retries = if mode in [:close, :kill], do: 1500, else: 2

    {:ok, server} =
      ThousandIsland.start_link(
        port: 0,
        transport_options: [ip: @ip],
        handler_module: Admission.Echo,
        handler_options: {attempts, mode},
        num_acceptors: 1,
        num_connections: 1,
        max_connections_retry_wait: 10,
        max_connections_retry_count: retries,
        read_timeout: :infinity
      )

    {:ok, {@ip, port}} = ThousandIsland.listener_info(server)
    acceptor = acceptor_pid(server)
    session = :trace.session_create(:admission, self(), [])
    :ok = :telemetry.attach(server, @event, &__MODULE__.spawn_error/4, self())

    try do
      # Trace only this acceptor. A failed start proves it has actually
      # accepted the waiting socket and tried to claim the occupied slot.
      1 = :trace.process(session, acceptor, true, [:call])

      1 =
        :trace.function(
          session,
          @start_child,
          [{:_, [], [{:return_trace}, {:message, false}]}],
          []
        )

      ctx = %{server: server, port: port, acceptor: acceptor, attempts: attempts}
      exercise(ctx, mode)
      await_empty(ctx)
      assert ^acceptor = acceptor_pid(server)
      assert {:ok, %{status: :running, active_connections: 0}} = ThousandIsland.info(server)
      assert {:ok, []} = ThousandIsland.connection_pids(server)
      refute_received {:spawn_error, _, _}

      IO.puts(
        "#{inspect(mode)}: #{:atomics.get(attempts, 1)} init calls, same acceptor, no remaining handlers"
      )
    after
      :trace.session_destroy(session)
      :telemetry.detach(server)
      ThousandIsland.stop(server)
    end
  end

  def spawn_error(@event, measurements, _metadata, driver) do
    send(driver, {:spawn_error, self(), Map.fetch(measurements, :error)})
  end

  defp acceptor_pid(server) do
    pool = ThousandIsland.Server.acceptor_pool_supervisor_pid(server)
    [sup] = ThousandIsland.AcceptorPoolSupervisor.acceptor_supervisor_pids(pool)
    {:acceptor, pid, _, _} = List.keyfind(Supervisor.which_children(sup), :acceptor, 0)
    pid
  end

  defp exercise(ctx, mode) when mode in [:close, :kill, :reject] do
    first = connect(ctx)
    owner = admitted(ctx, first)
    waiting = connect(ctx)
    assert {:error, :max_children} = attempt(ctx)
    assert {:ok, [^owner]} = ThousandIsland.connection_pids(ctx.server)
    echo(first)
    assert :atomics.get(ctx.attempts, 1) == 1

    if mode == :reject do
      # Both retries must fail too. The original handler stays usable.
      assert {:error, :max_children} = attempt(ctx)
      assert {:error, :max_children} = attempt(ctx)
      rejected(ctx, waiting, :error)
      echo(first)
      release(first, owner, :close)
      await_empty(ctx)
      finish(ctx, connect(ctx))
    else
      :ok = :gen_tcp.send(waiting, "?")
      assert {:error, :timeout} = :gen_tcp.recv(waiting, 1, 0)
      release(first, owner, mode)
      assert {:ok, "?"} = :gen_tcp.recv(waiting, 1, @timeout)
      finish(ctx, waiting, 2, true)
    end
  end

  # An empty listener whose handler refuses all three attempts. A real
  # capacity rejection never reaches init and emits the same event shape.
  defp exercise(ctx, :exhaust) do
    first = connect(ctx)
    for _ <- 1..3, do: assert({:error, :max_children} = attempt(ctx))
    rejected(ctx, first, :error)
    assert :atomics.get(ctx.attempts, 1) == 3
    assert {:ok, []} = ThousandIsland.connection_pids(ctx.server)
    finish(ctx, connect(ctx), 4)
    IO.puts("Observed three failed init calls and a spawn_error without an error field")
  end

  defp exercise(ctx, mode) do
    first = connect(ctx)

    reason =
      case mode do
        :ignore -> :ignore
        {:stop, reason} -> reason
      end

    expected = if mode == :ignore, do: :ignore, else: {:error, reason}
    assert ^expected = attempt(ctx)

    if reason == :max_children do
      # The same result as real saturation, this time on an empty listener.
      # Check whether this exact socket gets a second handler attempt.
      finish(ctx, first)
      IO.puts("Observed a second init on the same socket after {:stop, :max_children}")
    else
      rejected(ctx, first, {:ok, reason})
      assert {:ok, []} = ThousandIsland.connection_pids(ctx.server)
      finish(ctx, connect(ctx))
    end
  end

  defp attempt(%{acceptor: acceptor}) do
    assert_receive {:trace, ^acceptor, :return_from, @start_child, result}, @timeout
    result
  end

  defp connect(ctx) do
    {:ok, socket} = :gen_tcp.connect(@ip, ctx.port, [:binary, active: false], @timeout)
    socket
  end

  defp rejected(%{acceptor: acceptor}, socket, error) do
    assert_receive {:spawn_error, ^acceptor, ^error}, @timeout
    assert {:error, :closed} = :gen_tcp.recv(socket, 1, @timeout)
    :ok = :gen_tcp.close(socket)
  end

  defp echo(socket) do
    :ok = :gen_tcp.send(socket, "!")
    assert {:ok, "!"} = :gen_tcp.recv(socket, 1, @timeout)
  end

  # More retries can occur while the driver observes the first failure
  # and waits for the old handler to exit. Only the waiting case allows it.
  defp admission_result(ctx, true) do
    case attempt(ctx) do
      {:error, :max_children} -> admission_result(ctx, true)
      result -> result
    end
  end

  defp admission_result(ctx, false), do: attempt(ctx)

  defp admitted(ctx, socket, queued \\ false) do
    assert {:ok, pid} = admission_result(ctx, queued)
    echo(socket)
    assert {:ok, [^pid]} = ThousandIsland.connection_pids(ctx.server)
    assert {:ok, %{active_connections: 1}} = ThousandIsland.info(ctx.server)
    pid
  end

  defp finish(ctx, socket, expected \\ 2, queued \\ false) do
    pid = admitted(ctx, socket, queued)
    assert :atomics.get(ctx.attempts, 1) == expected
    release(socket, pid, :close)
  end

  # The driver can observe DOWN before DynamicSupervisor processes EXIT.
  defp await_empty(ctx, deadline \\ System.monotonic_time(:millisecond) + @timeout) do
    case ThousandIsland.connection_pids(ctx.server) do
      {:ok, []} ->
        :ok

      {:ok, [_]} ->
        assert System.monotonic_time(:millisecond) < deadline
        Process.sleep(5)
        await_empty(ctx, deadline)
    end
  end

  defp release(socket, pid, mode) do
    ref = Process.monitor(pid)

    reason =
      case mode do
        :close ->
          :ok = :gen_tcp.close(socket)
          {:shutdown, :peer_closed}

        :kill ->
          Process.exit(pid, :kill)
          :ok = :gen_tcp.close(socket)
          :killed
      end

    assert_receive {:DOWN, ^ref, :process, ^pid, ^reason}, @timeout
  end
end

for mode <- [:close, :kill, :reject, :ignore, {:stop, :refused}, {:stop, :max_children}, :exhaust] do
  Admission.run(mode)
end
