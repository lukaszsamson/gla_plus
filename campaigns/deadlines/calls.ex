defmodule Campaign.Deadlines do
  use GenServer

  def init(state), do: {:ok, state}

  def handle_call(:first, _, :remote) do
    receive do: (:release -> :ok)
    {:reply, :late, :committed}
  end

  def handle_call(:first, _, :local), do: {:reply, :early, :local}
  def handle_call(:retry, _, state), do: {:reply, state, state}

  def serve(alice) do
    {:ok, pid} = GenServer.start(__MODULE__, :remote, name: :service)
    send(alice, {:ready, pid})
    :ok
  end

  def idle(_), do: :ok

  # OTP collects in reverse order. The timeout at the remote node
  # must still drain the local answer already in the mailbox.
  # The same client makes its second request before draining anything.
  def multi(peer) do
    remote = receive do: ({:ready, pid} -> pid)
    {:ok, _} = GenServer.start(__MODULE__, :local, name: :service)
    nodes = [node(peer), node()]
    first = GenServer.multi_call(Enum.reverse(nodes), :service, :first, 500)
    send(remote, :release)
    second = GenServer.multi_call(nodes, :service, :retry, :infinity)
    {first, second, stray()}
  end

  def wait(peer), do: request(peer, :wait)
  def abandon(peer), do: request(peer, :abandon)
  def absolute(peer), do: request(peer, :absolute)

  defp request(peer, mode) do
    caller = self()
    req = :erpc.send_request(node(peer), fn -> work(caller) end)
    pid = receive do: ({:started, p} -> p)
    ref = Process.monitor(pid)

    first =
      case mode do
        :wait -> :erpc.wait_response(req, 5)
        :abandon -> abandon_request(req, 5)
        :absolute -> abandon_request(req, {:abs, System.monotonic_time(:millisecond) + 5})
      end

    send(pid, :release)
    receive do: (:committed -> :ok)
    receive do: ({:DOWN, ^ref, :process, ^pid, _} -> :ok)
    last = if mode == :wait, do: :erpc.receive_response(req, :infinity), else: :abandoned
    {first, last, stray()}
  end

  defp abandon_request(req, deadline) do
    :erpc.receive_response(req, deadline)
  catch
    :error, {:erpc, :timeout} -> :timeout
  end

  defp work(caller) do
    send(caller, {:started, self()})
    receive do: (:release -> :ok)
    send(caller, :committed)
    :answer
  end

  def batch(peer) do
    caller = self()
    here = node()

    result =
      :erpc.multicall(
        [node(peer), here],
        fn ->
          if node() == here, do: :local, else: work(caller)
        end,
        500
      )

    pid = receive do: ({:started, p} -> p)
    ref = Process.monitor(pid)
    send(pid, :release)
    receive do: (:committed -> :ok)
    receive do: ({:DOWN, ^ref, :process, ^pid, _} -> :ok)
    {result, stray()}
  end

  def ledger(caller) do
    {:ok, store} = Agent.start(fn -> [] end)
    send(caller, {:ledger, store})
    :ok
  end

  def retry(peer), do: charge(peer, :always)
  def dedup(peer), do: charge(peer, :once)

  # Wait for the first worker to start before retrying. The retry
  # returns before that worker is allowed to commit.
  defp charge(peer, mode) do
    store = receive do: ({:ledger, pid} -> pid)
    caller = self()
    site = node(peer)

    :timed_out =
      try do
        :erpc.call(
          site,
          fn ->
            send(caller, {:waiting, self()})
            receive do: (:go -> record(store, mode))
          end,
          5
        )
      catch
        :error, {:erpc, :timeout} -> :timed_out
      end

    first = receive do: ({:waiting, pid} -> pid)
    ref = Process.monitor(first)
    [:request] = :erpc.call(site, fn -> record(store, mode) end)
    send(first, :go)
    receive do: ({:DOWN, ^ref, :process, ^first, _} -> :ok)
    {:ok, entries} = :erpc.call(site, fn -> {:ok, Agent.get(store, & &1)} end)
    {entries, stray()}
  end

  defp record(store, mode) do
    Agent.get_and_update(store, fn entries ->
      next = if mode == :once and :request in entries, do: entries, else: [:request | entries]
      {next, next}
    end)
  end

  def once(view), do: correct(view, {[:request], :empty})

  defp stray do
    receive do
      _ -> :unexpected
    after
      0 -> :empty
    end
  end

  def correct(view, expected),
    do: view.result.alice == {:ok, expected} and view.result.bob == {:ok, :ok}

  def no_commit(view) do
    case view.result.alice do
      {:ok, {_, {[{_, :committed} | _], []}, _}} -> false
      _ -> true
    end
  end
end
