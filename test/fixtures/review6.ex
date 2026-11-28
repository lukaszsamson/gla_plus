# Review round 6: each function is a finding of the review, as a program
# whose result on the BEAM is the expected one.
defmodule Fix.R6.Srv do
  use GenServer

  def init(:wait), do: receive(do: (:never -> {:ok, 0}))
  def init(n), do: {:ok, n}
  def handle_call(:get, _from, n), do: {:reply, n, n}

  def handle_call(:stop_self, _from, n),
    do: {:reply, Fix.R6.caught(fn -> GenServer.stop(self()) end), n}

  def handle_info({:"$gla_stop", _}, n), do: {:noreply, n + 1}
  def handle_info(_, n), do: {:noreply, n}
end

defmodule Fix.R6 do
  alias Fix.R6.Srv

  def caught(f) do
    try do
      f.()
    catch
      # (without the pid, which is another one in every run)
      :exit, {reason, {m, f, [_ | rest]}} -> {:exit, reason, m, f, rest}
    end
  end

  # name: nil is no name
  def nil_name do
    {:ok, a} = GenServer.start_link(Srv, 1, name: nil)
    {:ok, b} = GenServer.start_link(Srv, 2, name: nil)
    {a != b, GenServer.whereis(nil), GenServer.call(b, :get)}
  end

  def register_nil(name \\ nil) do
    try do
      Process.register(self(), name)
    rescue
      FunctionClauseError -> :refused
    end
  end

  def register_twice do
    Process.register(self(), :one)

    try do
      Process.register(self(), :two)
    rescue
      ArgumentError -> {:raised, Process.whereis(:one) == self(), Process.whereis(:two)}
    end
  end

  # a spawned process that waits for ever does not keep the others from ending
  def spawned_waits do
    pid = spawn(fn -> receive(do: (:never -> :ok)) end)
    Process.alive?(pid)
  end

  def stop_dead_noproc do
    {:ok, s} = GenServer.start(Srv, 1)
    ref = Process.monitor(s)
    Process.exit(s, :kill)

    receive do
      {:DOWN, ^ref, _, _, _} -> caught(fn -> GenServer.stop(s, :noproc) end)
    end
  end

  def stop_dead_normal do
    {:ok, s} = GenServer.start(Srv, 1)
    ref = Process.monitor(s)
    Process.exit(s, :kill)

    receive do
      {:DOWN, ^ref, _, _, _} -> caught(fn -> GenServer.stop(s, :normal) end)
    end
  end

  def stop_self, do: caught(fn -> GenServer.stop(self()) end)

  def stop_self_server do
    {:ok, s} = GenServer.start_link(Srv, 1)
    {GenServer.call(s, :stop_self), GenServer.call(s, :get)}
  end

  # a message that looks like the model's own stop request is a message
  def stop_lookalike do
    {:ok, s} = GenServer.start_link(Srv, 0)
    send(s, {:"$gla_stop", :normal})
    GenServer.call(s, :get)
  end

  # only the process that monitors can take the monitor away
  def demonitor_other do
    me = self()

    child =
      spawn(fn ->
        receive do
          {:ref, ref} ->
            r = Process.demonitor(ref)
            send(me, {:demonitored, r})
        end
      end)

    ref = Process.monitor(child)
    send(child, {:ref, ref})

    receive do
      {:demonitored, r} ->
        receive do
          {:DOWN, ^ref, _, _, reason} -> {r, reason}
        end
    end
  end

  def start_timeout do
    Process.flag(:trap_exit, true)
    GenServer.start_link(Srv, :wait, timeout: 5)
  end

  # an effectful closure handed to a closure as an argument
  def closure_param do
    run = fn g -> g.() end
    me = self()
    run.(fn -> send(me, :hi) end)

    receive do
      :hi -> :got
    end
  end

  def closure_param_enum do
    me = self()
    funs = [fn -> send(me, 1) end, fn -> send(me, 2) end]
    Enum.each(funs, fn g -> g.() end)

    receive do
      1 ->
        receive do
          2 -> :both
        end
    end
  end

  # :sys requests other than the one GenServer.stop sends are not answered
  # by the model's GenServer loop
  def sys_get_state do
    {:ok, s} = GenServer.start_link(Srv, 7)
    :sys.get_state(s)
  end

  # the request as sys sends it, written out
  def sys_by_hand do
    {:ok, s} = GenServer.start_link(Srv, 7)
    ref = make_ref()
    send(s, {:system, {self(), ref}, :get_state})

    receive do
      {^ref, state} -> state
    end
  end

  def sys_suspend do
    {:ok, s} = GenServer.start_link(Srv, 7)
    :sys.suspend(s)
  end

  def exits_normal, do: exit(:normal)
end
