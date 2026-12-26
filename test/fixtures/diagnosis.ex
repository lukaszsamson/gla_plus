defmodule Fix.Diagnosis do
  use GenServer
  def init(map), do: {:ok, map}
  def handle_call({:get, key}, _, map), do: {:reply, Map.fetch!(map, key), map}
  def handle_call({:put, key, n}, _, map), do: {:reply, :ok, Map.put(map, key, n)}

  def add(pid, n) do
    old = GenServer.call(pid, {:get, :count}, :infinity)
    GenServer.call(pid, {:put, :count, old + n}, :infinity)
  end

  def toss, do: GlaPlus.Model.choose([true, false])
  def heads(view), do: view.result.coin == {:ok, true}

  def counted(view, n), do: view.state.srv.count == n

  def post(to, msg), do: send(to, msg)

  def take do
    first =
      receive do
        m -> m
      end

    receive do
      second -> {first, second}
    end
  end

  def in_order(view), do: view.result.reader == {:ok, {:first, :second}}

  def skip do
    receive do
      :second -> :ok
    end

    receive do
      :first -> :ok
    end
  end

  def never(_), do: false

  def watch do
    Process.flag(:trap_exit, true)

    pid =
      spawn(fn ->
        receive do
          :go -> :ok
        end
      end)

    ref = Process.monitor(pid)
    Process.link(pid)
    Process.send_after(pid, :go, 1)

    receive do
      {:DOWN, ^ref, :process, ^pid, _} -> :ok
    end
  end

  def post_both(box, reader, value) do
    send(box, value)
    send(reader, value)
  end

  def ordered(view), do: view.result.reader != {:ok, {:second, :first}}
  def covered(_), do: true
  def die(srv), do: Process.exit(srv, :kill)
  def ask(srv), do: GenServer.call(srv, :read)
  def ask_cut(srv), do: GenServer.call(srv, :cut, :infinity)

  def late(peer) do
    first = Process.monitor(peer)
    Process.exit(peer, :kill)

    receive do
      {:DOWN, ^first, _, _, _} -> :ok
    end

    ref = Process.monitor(peer)

    receive do
      {:DOWN, ^ref, _, _, reason} -> exit({:late, reason})
    end
  end

  def shared do
    Process.register(self(), :worker)
    :persistent_term.put(:owner, Process.whereis(:worker))
    :persistent_term.get(:owner)
  end

  def unwatch do
    pid =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    ref = Process.monitor(pid)
    send(pid, :stop)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    end

    Process.demonitor(ref, [:info])
  end

  def alive(peer), do: Process.alive?(peer)
  def done, do: :done
  def seen(v), do: v.result.alice != {:ok, false}

  def cancel do
    timer = Process.send_after(self(), :late, 1)
    Process.cancel_timer(timer)
  end

  def cut(peer), do: Node.disconnect(node(peer))

  def wait_for_cut(peer) do
    ref = Process.monitor(peer)
    send(peer, :ready)

    receive do
      {:DOWN, ^ref, _, _, reason} -> exit({:lost, reason})
    end
  end

  def cut_when_ready(peer), do: receive(do: (:ready -> cut(peer)))

  def fill(reader) do
    t = :ets.new(:items, [:public, :named_table, {:keypos, 2}])
    :ets.insert(t, {1, :first})
    :ets.insert(t, {2, :other})
    send(reader, {t, :first})

    receive do
      :read -> :ets.delete(t, :first)
    end

    send(reader, :deleted)
    receive do: (:done -> :ok)
  end

  def lookup(writer) do
    receive do
      {t, key} ->
        rows = :ets.lookup(t, key)
        send(writer, :read)
        receive do: (:deleted -> :ok)
        member = :ets.member(t, key)
        send(writer, :done)
        {rows, member}
    end
  end

  def both_counted(v), do: v.result.alice == {:ok, 2}
end

defmodule Fix.Diagnosis.Counter do
  use GenServer
  def init(n), do: {:ok, n}
  def handle_call(:read, _, 0), do: {:reply, 0, 0}
  def handle_call(:read, _, n), do: {:reply, n, n}
  def handle_call({:write, n}, _, _), do: {:reply, :ok, n}
  def handle_call({:put, n}, _, n), do: {:reply, :stale, n}
  def handle_call({:put, n}, _, _), do: {:reply, :ok, n}
  def handle_call({:set, n}, _, _), do: {:reply, :ok, n}
  def handle_call(:nop, _, n), do: {:reply, :ok, n}

  def handle_call(:cut, {caller, _}, n) do
    Node.disconnect(node(caller))
    {:noreply, n}
  end

  def add(pid, mode) do
    n = GenServer.call(pid, :read)

    case {mode, n} do
      {:skip, 1} ->
        :skipped

      {:nop, 1} ->
        GenServer.call(pid, :nop)
        :skipped

      {:guarded, _} ->
        GenServer.call(pid, {:put, n + 1})

      {:early, 0} ->
        :skipped

      {:early, _} ->
        GenServer.call(pid, {:write, 7})
        GenServer.call(pid, {:write, 9})

      {:crash, _} ->
        GenServer.call(pid, {:write, n + 1})
        if GlaPlus.Model.choose([true, false]), do: exit(:boom), else: :wrote

      {:coin, _} ->
        case GlaPlus.Model.choose([:write, :set]) do
          :write ->
            GenServer.call(pid, {:write, n + 1})
            :bad

          :set ->
            GenServer.call(pid, {:set, n + 1})
            :good
        end

      _ ->
        GenServer.call(pid, {:write, n + 1})
        :wrote
    end
  end

  def below_seven(v), do: v.state.srv != 7
  def no_crash(v), do: v.result.bob != {:exit, :boom}
  def counted(v), do: v.state.srv == 2
  def wrote(v), do: v.state.srv != 1 or v.result.bob != {:ok, :wrote}
  def good(v), do: v.result.bob == {:ok, :good} or v.state.srv == 2
end
