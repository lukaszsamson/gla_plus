# Names {:via, module, name} with modules of the scenario (step 213,
# test/step213_via_modules_test.exs). Every function runs on the BEAM too.
defmodule Fix.ViaMods do
  # What a callback does, or an init/1: the case says it.
  defmodule Act do
    def act({:ret, value}), do: value
    def act({:error, reason}), do: :erlang.error(reason)
    def act({:exit, reason}), do: exit(reason)
    def act({:throw, value}), do: throw(value)
    def act({:slow, ms, act}), do: Process.sleep(ms) && act(act)
    def act(:self), do: self()
    def act(:server), do: Process.whereis(:vm_server) || :undefined
    def act(:dead), do: :ets.lookup_element(:vm_log, :dead, 2)

    # who did what, in this order (the caller of the operation, or another
    # process: the new one)
    def note(what) do
      who = if :ets.lookup_element(:vm_log, :caller, 2) == self(), do: :caller, else: :new
      :ets.insert(:vm_notes, {:ets.update_counter(:vm_log, :n, 1), who, what})
    end
  end

  defmodule Server do
    use GenServer
    import Act

    def start_link(name, arg \\ {:ret, {:ok, 1}}),
      do: GenServer.start_link(__MODULE__, arg, name: name)

    def init({:noted, act}) do
      note(:init)
      act(act)
    end

    def init(act), do: act(act)
    def handle_call(:get, _from, x), do: {:reply, x, x}
    def handle_cast({:put, x}, _), do: {:noreply, x}
    def terminate(_, {:ends_in, ms}), do: Process.sleep(ms)
    def terminate(_, _), do: :ok
  end

  defmodule Machine do
    @behaviour :gen_statem
    def callback_mode, do: :handle_event_function

    def init(arg) do
      with {:ok, x} <- Server.init(arg), do: {:ok, :on, x}
    end

    def handle_event({:call, from}, :get, :on, x), do: {:keep_state_and_data, [{:reply, from, x}]}
    def handle_event(:cast, {:put, x}, :on, _), do: {:keep_state, x}
  end

  # A name is a key and the time that its user needs for a registration,
  # before the table is asked and again after it has said no.
  defmodule Key do
    def key({key, _}), do: key
    def key(key), do: key

    def timed({_, ms}, register) when ms > 0 do
      Process.sleep(ms)
      answer = register.()
      if answer == :no, do: Process.sleep(ms)
      answer
    end

    def timed(_, register), do: register.()
  end

  # A table in ETS, of names that nobody takes away from the dead.
  defmodule Table do
    import Key

    def whereis_name(name) do
      case :ets.lookup(:vm_names, key(name)) do
        [{_, pid}] -> pid
        [] -> :undefined
      end
    end

    def register_name(name, pid) do
      timed(name, fn ->
        if :ets.insert_new(:vm_names, {key(name), pid}), do: :yes, else: :no
      end)
    end

    def unregister_name(name), do: :ets.delete(:vm_names, key(name))

    def send(name, msg) do
      case whereis_name(name) do
        :undefined -> exit({:badarg, {name, msg}})
        pid -> Kernel.send(pid, msg)
      end
    end
  end

  # The same, but it looks and then writes: two can be told :yes.
  defmodule Loose do
    defdelegate whereis_name(name), to: Table
    defdelegate unregister_name(name), to: Table
    defdelegate send(name, msg), to: Table

    def register_name({key, ms} = name, pid) do
      free = Table.whereis_name(name) == :undefined
      Process.sleep(ms)
      if free, do: :ets.insert(:vm_names, {key, pid})
      if free, do: :yes, else: :no
    end
  end

  # A table in a server: a callback is a call, and other processes run in it.
  defmodule Served do
    use GenServer
    import Key
    def start_link, do: GenServer.start_link(__MODULE__, nil, name: :vm_table)
    def whereis_name(name), do: ask({:whereis, key(name)})
    def register_name(name, pid), do: timed(name, fn -> ask({:register, key(name), pid}) end)
    def unregister_name(name), do: ask({:unregister, key(name)})
    defp ask(what), do: GenServer.call(:vm_table, what, :infinity)

    def send(name, msg) do
      pid = whereis_name(name)
      if pid == :undefined, do: exit({:badarg, {name, msg}}), else: Kernel.send(pid, msg)
    end

    def init(_), do: {:ok, %{}}

    def handle_call({:whereis, name}, _, names),
      do: {:reply, Map.get(names, name, :undefined), names}

    def handle_call({:register, name, pid}, _, names) do
      if is_map_key(names, name),
        do: {:reply, :no, names},
        else: {:reply, :yes, Map.put(names, name, pid)}
    end

    def handle_call({:unregister, name}, _, names), do: {:reply, :ok, Map.delete(names, name)}
  end

  # A module whose name is what its callbacks do (:table: as Table does),
  # and which writes down who called it.
  defmodule Odd do
    import Act

    def whereis_name(%{w: act}) do
      note(:whereis)
      if act == :table, do: Table.whereis_name(:it), else: act(act)
    end

    def register_name(%{r: act}, pid) do
      note({:register, pid == self()})
      if act == :table, do: Table.register_name(:it, pid), else: act(act)
    end

    def unregister_name(%{u: act}) do
      note(:unregister)
      if act == :table, do: Table.unregister_name(:it), else: act(act)
    end

    def send(%{s: act}, msg) do
      note(:send)
      if act == :deliver, do: Kernel.send(:vm_server, msg), else: act(act)
    end
  end

  # A module without some of the callbacks.
  defmodule Half do
    def whereis_name(_), do: :undefined
  end

  defp tables do
    for t <- [:vm_names, :vm_log], do: :ets.new(t, [:named_table, :public])
    :ets.new(:vm_notes, [:named_table, :public, :ordered_set])
    :ets.insert(:vm_log, [{:n, 0}, {:caller, self()}])
  end

  defp notes, do: for({_, who, what} <- :ets.tab2list(:vm_notes), do: {who, what})

  # A term without what differs between the model and the BEAM, or between
  # two runs: stack traces, and pids that are nobody's in particular.
  defp shape(pid) when pid == self(), do: :me

  defp shape(pid) when is_pid(pid) do
    cond do
      pid == Process.whereis(:vm_server) -> :server
      Process.alive?(pid) -> :alive
      true -> :dead
    end
  end

  defp shape({reason, []}), do: shape(reason)
  defp shape({reason, [{_, _, _, _} | _]}), do: shape(reason)
  defp shape({a, b}), do: {shape(a), shape(b)}
  defp shape({a, b, c}), do: {shape(a), shape(b), shape(c)}
  defp shape([h | t]), do: [shape(h) | shape(t)]
  defp shape(other), do: other

  defp attempt(fun) do
    {:value, fun.()}
  catch
    kind, reason -> {kind, reason}
  end

  # ---- a server that is there, and a name that leads to it, or does not

  def use(op, act) do
    tables()
    {dead, ref} = spawn_monitor(fn -> :ok end)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    :ets.insert(:vm_log, {:dead, dead})

    {:ok, pid} =
      if op in [:sm_call, :sm_cast],
        do: :gen_statem.start(Machine, {:ret, {:ok, 1}}, []),
        else: GenServer.start(Server, {:ret, {:ok, 1}})

    Process.register(pid, :vm_server)
    got = shape(attempt(fn -> op(op, {:via, Odd, %{w: act, s: act}}) end))
    left = if Process.alive?(pid), do: :gen_server.call(pid, :get, :infinity), else: :ended
    if left != :ended, do: :gen_server.stop(pid)
    {got, left, notes()}
  end

  defp op(:whereis, name), do: GenServer.whereis(name)
  defp op(:call, name), do: GenServer.call(name, :get, :infinity)
  defp op(:erl_call, name), do: :gen_server.call(name, :get, :infinity)
  defp op(:erl_call2, name), do: :gen_server.call(name, :get)
  defp op(:sm_call, name), do: :gen_statem.call(name, :get)
  defp op(:stop, name), do: GenServer.stop(name)
  defp op(:erl_stop, name), do: :gen_server.stop(name)
  defp op(:get_state, name), do: :sys.get_state(name, :infinity)
  # (it returns before the server has ended)
  defp op(:terminate, name) do
    ref = Process.monitor(:vm_server)
    :ok = :sys.terminate(name, :normal, :infinity)
    receive do: ({:DOWN, ^ref, _, _, :normal} -> :ok)
  end

  defp op(:cast, name), do: GenServer.cast(name, {:put, 2})
  defp op(:erl_cast, name), do: :gen_server.cast(name, {:put, 2})
  defp op(:sm_cast, name), do: :gen_statem.cast(name, {:put, 2})

  # (the name in the message of a request that failed is the caller's)
  defp op(:request, name),
    do: :gen_server.receive_response(:gen_server.send_request(name, :get), :infinity)

  # (GenServer.call/3 refuses a time before it asks for the name)
  defp op(:bad_time, name), do: GenServer.call(name, :get, -1)

  def marker do
    :gen_server.start({:"$gla_via", Odd, :it}, Server, {:ret, {:ok, 1}}, [])
    :started
  catch
    :error, reason -> reason
  end

  # ---- a start: what it returns, who was asked for what in which order,
  # what the table of names has then, and that no message is left

  def start(op, acts, init) do
    Process.flag(:trap_exit, true)
    tables()
    {dead, ref} = spawn_monitor(fn -> :ok end)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    :ets.insert(:vm_log, {:dead, dead})
    name = Enum.into(acts, %{w: :table, r: :table, u: :table})
    got = attempt(fn -> run(op, {:via, Odd, name}, {:noted, init}) end)

    row =
      case {Table.whereis_name(:it), got} do
        {:undefined, _} -> :free
        {pid, {:value, {:ok, pid}}} -> :its
        {pid, _} -> shape(pid)
      end

    mail = receive(do: (m -> shape(m)), after: (0 -> :none))
    shown = shape(got)

    with {:value, {:ok, pid}} <- got do
      :gen_server.stop(pid)
    end

    {shown, notes(), row, mail}
  end

  defp run(:start_link, name, arg), do: GenServer.start_link(Server, arg, name: name)
  defp run(:start, name, arg), do: GenServer.start(Server, arg, name: name)
  defp run(:erl_start, name, arg), do: :gen_server.start(name, Server, arg, [])
  defp run(:erl_start_link, name, arg), do: :gen_server.start_link(name, Server, arg, [])
  defp run(:sm_start, name, arg), do: :gen_statem.start(name, Machine, arg, [])
  defp run(:sm_start_link, name, arg), do: :gen_statem.start_link(name, Machine, arg, [])
  defp run(:agent, name, arg), do: Agent.start_link(fn -> Server.init(arg) end, name: name)

  defp run(:supervisor, name, {:noted, _}),
    do: Supervisor.start_link([], strategy: :one_for_one, name: name)

  defp run(:dynamic, name, {:noted, _}),
    do: DynamicSupervisor.start_link(strategy: :one_for_one, name: name)

  # ---- a name from its start to its end, with each table

  defp table(Served) do
    tables()
    {:ok, _} = Served.start_link()
  end

  defp table(_), do: tables()

  def life(mod) do
    table(mod)
    name = {:via, mod, {:life, 0}}
    before = {GenServer.whereis(name), attempt(fn -> GenServer.call(name, :get, :infinity) end)}
    lost = GenServer.cast(name, {:put, 9})
    {:ok, pid} = Server.start_link(name)
    again = Server.start_link(name) == {:error, {:already_started, pid}}
    :ok = GenServer.cast(name, {:put, 2})
    seen = {GenServer.call(name, :get, :infinity), GenServer.whereis(name) == pid}
    each = Enum.map([name, pid], fn n -> GenServer.whereis(n) == pid end)
    :ok = GenServer.stop(name)
    # (nobody took the name away)
    stale = shape(attempt(fn -> GenServer.call(name, :get, :infinity) end))
    still = Server.start_link(name) == {:error, {:already_started, pid}}
    {before, lost, again, seen, each, stale, still}
  end

  # a named supervisor, and children with such names

  def tree(mod) do
    table(mod)
    top = {:via, mod, {:top, 0}}
    child = {:via, mod, {:child, 0}}

    {:ok, sup} =
      Supervisor.start_link([%{id: :c, start: {Server, :start_link, [child]}}],
        strategy: :one_for_one,
        name: top
      )

    [{:c, pid, :worker, _}] = Supervisor.which_children(top)
    seen = {GenServer.whereis(top) == sup, GenServer.whereis(child) == pid}

    taken =
      case Supervisor.start_child(top, %{id: :d, start: {Server, :start_link, [child]}}) do
        {:error, {:already_started, ^pid}} -> :taken
      end

    :ok = Supervisor.stop(top)
    {seen, taken, Process.alive?(pid)}
  end

  def agent(mod) do
    table(mod)
    name = {:via, mod, {:agent, 0}}
    {:ok, _} = Agent.start_link(fn -> 1 end, name: name)
    :ok = Agent.update(name, &(&1 + 1))
    got = Agent.get(name, & &1)
    :ok = Agent.stop(name)
    got
  end

  # ---- races (the times put the BEAM on one of the ways; the model has no
  # clock and takes them all)

  # two starts under one name
  def starts(mod, wait_a, wait_b, inside) do
    table(mod)
    me = self()
    name = {:via, mod, {:race, inside}}

    begin = fn wait ->
      Process.sleep(wait)
      GenServer.start(Server, {:ret, {:ok, 1}}, name: name)
    end

    {_, ref} = spawn_monitor(fn -> Kernel.send(me, {:other, begin.(wait_b)}) end)
    a = begin.(wait_a)
    b = receive(do: ({:other, b} -> b))
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    owner = GenServer.whereis(name)
    for {:ok, pid} <- [a, b], do: :gen_server.stop(pid)
    {told(a, b), told(b, a), who(owner, a, b)}
  end

  defp told({:ok, _}, _), do: :ok
  defp told({:error, {:already_started, pid}}, {:ok, pid}), do: :the_others
  defp told(other, _), do: {:other, other}
  defp who(pid, {:ok, pid}, _), do: :a
  defp who(pid, _, {:ok, pid}), do: :b
  defp who(_, _, _), do: :nobody

  # a call, and the end of the server, which takes a while
  def call_and_death(mod, wait_call, wait_stop, ending) do
    table(mod)
    name = {:via, mod, {:race, 0}}
    {:ok, pid} = GenServer.start(Server, {:ret, {:ok, {:ends_in, ending}}}, name: name)

    {_, ref} =
      spawn_monitor(fn ->
        Process.sleep(wait_stop)
        :gen_server.stop(pid)
        mod.unregister_name({:race, 0})
      end)

    Process.sleep(wait_call)

    got =
      case attempt(fn -> GenServer.call(name, :get, :infinity) end) do
        {:exit, {reason, {GenServer, :call, [^name | _]}}} -> {:exit, reason}
        {:value, {:ends_in, ^ending}} -> :answer
      end

    receive do: ({:DOWN, ^ref, _, _, _} -> got)
  end

  # a start whose init/1 gives no server, and another one under the name,
  # which needs `slow` for its registration
  def failing(mod, wait_a, wait_b, inside, slow) do
    table(mod)
    me = self()

    {_, ref} =
      spawn_monitor(fn ->
        Process.sleep(wait_a)
        arg = {:slow, inside, {:ret, :ignore}}
        first = GenServer.start(Server, arg, name: {:via, mod, {:race, 0}})
        Kernel.send(me, {:first, first})
      end)

    Process.sleep(wait_b)
    b = GenServer.start(Server, {:ret, {:ok, 1}}, name: {:via, mod, {:race, slow}})
    a = receive(do: ({:first, a} -> a))
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
    owner = GenServer.whereis({:via, mod, {:race, 0}})

    got =
      case {a, b} do
        {:ignore, {:ok, pid}} -> {:ignore, :ok, owner == pid}
        # (it was the name of the first, and is nobody's by now)
        {:ignore, {:error, {:already_started, :undefined}}} -> {:ignore, :nobody, owner}
        {:ignore, {:error, {:already_started, pid}}} -> {:ignore, :taken, shape(pid), owner}
        {{:error, {:already_started, pid}}, {:ok, pid}} -> {:taken, :ok, owner == pid}
      end

    with {:ok, pid} <- b, do: :gen_server.stop(pid)
    got
  end

  # ---- PartitionSupervisor as the module (`modules: [PartitionSupervisor]`;
  # its registry is Elixir's own on the BEAM and started here in the model)

  def two, do: 2
  def lock(_registry, _key, fun), do: fun.()

  def registry do
    PartitionSupervisor.Registry.KeyPartition0 =
      Registry.Partition.key_name(PartitionSupervisor.Registry, 0)

    PartitionSupervisor.Registry.PIDPartition0 =
      Registry.Partition.pid_name(PartitionSupervisor.Registry, 0)

    {:ok, _} = Registry.start_link(keys: :unique, name: PartitionSupervisor.Registry)
    :ok
  end

  def partitions do
    child = %{id: :c, start: {GenServer, :start_link, [Server, {:ret, {:ok, 1}}]}}
    {:ok, _} = PartitionSupervisor.start_link(name: :vm_pool, child_spec: child, partitions: 2)
    one = {:via, PartitionSupervisor, {:vm_pool, 1}}
    before = GenServer.call(one, :get, :infinity)
    :ok = GenServer.cast(one, {:put, 2})
    other = GenServer.call({:via, PartitionSupervisor, {:vm_pool, 0}}, :get, :infinity)
    got = {before, GenServer.call(one, :get, :infinity), other, is_pid(GenServer.whereis(one))}
    :ok = PartitionSupervisor.stop(:vm_pool)
    got
  end

  # ---- what stops the check
  def half(op) do
    tables()
    name = {:via, Half, :x}

    case op do
      :start -> GenServer.start(Server, {:ret, {:ok, 1}}, name: name)
      :cast -> GenServer.cast(name, :x)
    end
  end

  def unknown(op, module \\ String) do
    name = {:via, module, :x}

    case op do
      :start -> GenServer.start(Server, {:ret, {:ok, 1}}, name: name)
      :request -> :gen_server.send_request(name, :x)
      _ -> op(op, name)
    end
  end
end
