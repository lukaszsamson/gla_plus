# A state machine whose returns are given to it. It tells its owner every
# event: {State, Type, Content}.
defmodule Fix.BehaviourFixes.Machine do
  @behaviour :gen_statem

  # (:update written here: the atom is in the code, as in a real program)
  def start_link(plan), do: :gen_statem.start_link(__MODULE__, plan, [])
  def callback_mode, do: [:handle_event_function, :state_enter]
  def init({owner, plan}), do: {:ok, :a, {owner, plan}, Map.get(plan, :init, [])}

  def handle_event(:enter, _old, :a, {_, %{init_enter: name}} = data),
    do: {:keep_state, data, [{{:timeout, name}, :update, :new}]}

  # (the state enter call after repeat_state, not the one after init/1)
  def handle_event(:enter, _old, state, {_, plan}) do
    if Process.get(:gone), do: {:keep_state_and_data, plan[{:enter, state}] || []}, else: go()
  end

  def handle_event(type, content, state, {owner, plan} = data) do
    send(owner, {state, type, content})

    case plan[{state, content}] do
      nil -> :keep_state_and_data
      {:next, next, acts} -> {:next_state, next, data, acts}
      {:repeat, acts} -> {:repeat_state_and_data, acts}
      {:keep, acts} -> {:keep_state_and_data, acts}
    end
  end

  defp go do
    Process.put(:gone, true)
    :keep_state_and_data
  end
end

# The idle timeout of a GenServer: what comes after the state in a return.
defmodule Fix.BehaviourFixes.Idle do
  use GenServer

  def init({owner, where, idle}) do
    if where == :init, do: {:ok, {owner, idle}, idle}, else: {:ok, {owner, idle}}
  end

  def handle_cast(:start, {_, idle} = s), do: {:noreply, s, idle}

  def handle_info(what, {owner, _} = s) do
    send(owner, {:idle, what})
    {:noreply, s}
  end
end

# gen_statems without terminate/3 that stop with a reply.
defmodule Fix.BehaviourFixes.Bye do
  @behaviour :gen_statem

  def callback_mode, do: :handle_event_function
  def init(_), do: {:ok, :up, 0}

  def handle_event({:call, f}, :stop, _, _),
    do: {:stop_and_reply, :normal, [{:reply, f, :bye}]}

  def handle_event({:call, f}, :stop_data, _, _),
    do: {:stop_and_reply, {:shutdown, 1}, {:reply, f, :bye}, 1}

  def handle_event({:call, f}, :throw, _, _),
    do: throw({:stop_and_reply, :shutdown, [{:reply, f, :bye}]})

  def handle_event({:call, f}, :two, _, _),
    do: {:stop_and_reply, :normal, [{:reply, f, :bye}, {:reply, f, :again}]}

  # (the reply goes out before gen_statem gets to the bad action)
  def handle_event({:call, f}, :bad, _, _),
    do: {:keep_state_and_data, [{:reply, f, :bye}, {:next_event, :nonsense, 1}]}
end

defmodule Fix.BehaviourFixes do
  # ---- state enter calls

  def machine(plan, events) do
    {:ok, pid} = Fix.BehaviourFixes.Machine.start_link({self(), plan})
    Enum.each(events, &:gen_statem.cast(pid, &1))
    seen()
  end

  defp seen do
    receive do
      {_, _, _} = event -> [event | seen()]
    after
      600 -> []
    end
  end

  # ---- the idle timeout and :sys.get_state

  def idle(where, idle, asks) do
    {:ok, pid} = GenServer.start_link(Fix.BehaviourFixes.Idle, {self(), where, idle})
    if where == :cast, do: GenServer.cast(pid, :start)

    for _ <- 1..asks do
      Process.sleep(100)
      _ = :sys.get_state(pid)
    end

    Process.send_after(self(), :mark, 150)
    {two(), two()}
  end

  defp two do
    receive do
      {:idle, what} -> what
      :mark -> :mark
    end
  end

  # ---- a cast to what is no server

  def casts(dests) do
    {:ok, pid} = GenServer.start_link(Fix.BehaviourFixes.Idle, {self(), :none, 1})

    for d <- [{:ok, pid}, [pid], make_ref(), pid | dests] do
      [
        shown(fn -> GenServer.cast(d, :start) end),
        shown(fn -> :gen_server.cast(d, :start) end),
        shown(fn -> :gen_statem.cast(d, :start) end)
      ]
    end
  end

  defp shown(f) do
    f.()
  rescue
    FunctionClauseError -> :function_clause
  end

  # (nothing takes the error)
  def slip do
    srv = GenServer.start(Fix.BehaviourFixes.Idle, {self(), :none, 1})
    GenServer.cast(srv, :start)
  end

  # ---- two nodes

  def asks(_other, request) do
    receive do
      {:server, pid, ref} ->
        # (a reference of the other node and a pid in a tuple)
        {shown(fn -> GenServer.cast(ref, 1) end), shown(fn -> GenServer.cast({:ok, pid}, 1) end),
         :gen_statem.call(pid, request)}
    end
  catch
    :exit, _ -> :exit
  end

  for request <- [:stop, :stop_data, :throw, :two, :bad] do
    def unquote(:"ask_#{request}")(other), do: asks(other, unquote(request))
  end

  def serves(other) do
    {:ok, pid} = :gen_statem.start(Fix.BehaviourFixes.Bye, nil, [])
    ref = Process.monitor(pid)
    send(other, {:server, pid, ref})

    receive do
      {:DOWN, ^ref, :process, ^pid, {{:bad_action_from_state_function, _}, _}} -> :bad_action
      {:DOWN, ^ref, :process, ^pid, reason} -> reason
    end
  end

  # ---- demonitor with :flush

  def flush(how, opts) do
    # the monitor is there: it is removed, and nothing is flushed
    {pid, ref} = monitored(how)
    forge(ref, [:DOWN, :event])
    active = Process.demonitor(ref, opts)
    send(pid, :go)
    active = {active, left(ref)}

    # it has fired: the first tuple of five with the reference goes
    {pid, ref} = monitored(how)
    send(pid, :go)
    Process.sleep(10)
    forge(ref, [:DOWN, :event, :other])
    fired = {Process.demonitor(ref, opts), left(ref)}

    {pid, ref} = monitored(how)
    forge(ref, [:other, :event])
    send(self(), {:event, ref, :four, 0})
    send(pid, :go)
    Process.sleep(10)
    late = {Process.demonitor(ref, opts), left(ref)}

    # no monitor at all
    ref = make_ref()
    forge(ref, [:a, :b])
    {active, fired, late, {Process.demonitor(ref, opts), left(ref)}}
  end

  defp monitored(:spawn_monitor), do: spawn_monitor(&job/0)
  defp monitored(:tagged_spawn), do: :erlang.spawn_opt(&job/0, monitor: [tag: :event])

  defp monitored(:tagged_monitor) do
    pid = spawn(&job/0)
    {pid, :erlang.monitor(:process, pid, tag: :event)}
  end

  defp job, do: receive(do: (:go -> :ok))

  defp forge(ref, tags), do: Enum.each(tags, &send(self(), {&1, ref, 0, 0, :forged}))

  defp left(ref) do
    receive do
      {tag, ^ref, _, _, what} -> [{tag, what} | left(ref)]
      {tag, ^ref, :four, 0} -> [{tag, :four} | left(ref)]
    after
      0 -> []
    end
  end
end
