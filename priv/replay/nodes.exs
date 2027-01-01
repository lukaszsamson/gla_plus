# The part of a replay script for nodes that is the same in every script
# (GlaPlus.Replay.Nodes writes it in front of the steps of the trace).
#
# Each standalone script compiles these helpers for a single run. Skip
# the costly SSA optimizations here only. The scenario and the OTP code
# that the script instruments still get their usual compiler options.

defmodule GlaReplay.Epmd do
  # What a node asks instead of epmd: the port of another node is a port
  # of the script, which passes on what the two nodes send each other.
  # Nothing is registered outside, so no name can clash.
  def start_link, do: :ignore
  def listen_port_please(_name, _host), do: {:ok, 0}

  def register_node(name, port, _family \\ :inet) do
    :persistent_term.put(:gla_dist_port, port)
    {:ok, creation(to_charlist(name))}
  end

  def address_please(name, _host, _family), do: {:ok, {127, 0, 0, 1}, port(name), 6}
  def port_please(name, _host, _timeout \\ :infinity), do: {:port, port(name), 6}
  def names(_host \\ nil), do: {:ok, []}

  defp port(name) do
    {:ok, ports} = :init.get_argument(:gla_ports)
    name = to_charlist(name)
    [port] = for [^name, port] <- ports, do: port
    :erlang.list_to_integer(port)
  end

  defp creation(_name) do
    {:ok, [[n]]} = :init.get_argument(:gla_creation)
    :erlang.list_to_integer(n)
  end
end

defmodule GlaReplay.Gate do
  @compile [:no_bool_opt, :no_ssa_opt]

  # What the script puts into the scenario's code: before a call that
  # another process can see, and at the start and the end of a callback,
  # the process stops until the script lets it go on. The stop is no
  # message: the process waits for a row of a table and never looks at its
  # mailbox. The call itself is the program's own.
  def stop(what) do
    k = :ets.update_counter(:gla_gates, {self(), :at}, 1, {{self(), :at}, 0})
    send(:gla_agent, {:at, self(), k, what})
    spin(k)
  end

  defp spin(k) do
    if :ets.member(:gla_gates, {self(), :timer}) do
      receive do
      after
        1 -> :ok
      end
    else
      :erlang.yield()
    end

    case :ets.lookup(:gla_gates, {self(), :go}) do
      [{_, ^k, value}] -> value
      _ -> spin(k)
    end
  end

  # (what the harness of the nodes does, or the checker chooses: the
  # script has the answer)
  def effect(op, _m, _f, args, loc) when op in ["choose", "node_stop", "node_start"] do
    {:value, value} = stop({:before, op, args, loc})
    if op != "choose", do: stop(:after)
    value
  end

  # With no connection and no dial, OTP can consume the monitor DOWNs
  # before the agent can suspend the caller. Stop at the actual exit
  # instead, before the program can catch it and go on.
  def effect("stop", m, f, [to | _] = args, loc) do
    never = stop({:before, "stop", args, loc}) == :never
    site = if is_pid(to), do: node(to), else: elem(to, 1)

    if never and site not in Node.list(:connected) do
      try do
        apply(m, f, args)
      catch
        :exit, reason ->
          error =
            case reason do
              {error, {_, :stop, _}} -> error
              _ -> reason
            end

          if match?({{:nodedown, ^site}, {:sys, :terminate, [^to | _]}}, error),
            do: stop({:stop_down, to, m})

          :erlang.raise(:exit, reason, __STACKTRACE__)
      end
    else
      apply(m, f, args)
    end
  end

  # (the caller can wait: there is no stop behind it)
  def effect(op, m, f, args, loc) when op in ["call", "start"] do
    stop({:before, op, args, loc})
    apply(m, f, args)
  end

  def effect(op, m, f, args, loc) when op in ["start_timer", "cancel_timer"] do
    stop({:before, op, args, loc})
    result = apply(m, f, args)
    # OTP 29 pauses a suspended process's timers. While one is set
    # keep the process at the ETS gate, without suspending it.
    case op do
      "start_timer" ->
        :ets.update_counter(:gla_gates, {self(), :timer}, 1, {{self(), :timer}, 0})

      _ when is_integer(result) ->
        timer_over(self())

      _ ->
        :ok
    end

    stop({:timer, result})
    result
  end

  def effect("multi_monitor", m, f, [:process, _, [tag: tag]] = args, loc) do
    gated("monitor", args, loc, fn ->
      ref = apply(m, f, args)
      :ets.insert(:gla_gates, {{self(), tag, ref}, :monitor})
      ref
    end)
  end

  def effect("erpc", :erlang, :spawn_request, [site, :erpc, f, args, opts], loc) do
    gated("erpc", [site], loc, fn ->
      ref = :erlang.spawn_request(site, __MODULE__, :worker, [self(), f, args], opts)
      tag = :proplists.get_value(:reply_tag, opts, :spawn_reply)
      :ets.insert(:gla_gates, {{self(), tag, ref}, site})
      ref
    end)
  end

  # The lock client is OTP's global module. Leave its local probe,
  # rollback and transaction callback in place.
  def effect("gl_available", :ets, :lookup, [:global_locks, key], _) do
    stop({:before, "gl_available", [key], nil})
    rows = :ets.lookup(:global_locks, key)
    stop({:gl_probe, rows})
    rows
  end

  def effect(
        "gl_call",
        :gen_server,
        :multi_call,
        [sites, :global_name_server, {action, id}] = args,
        _
      ) do
    case sites do
      [] ->
        apply(:gen_server, :multi_call, args)

      [site] when site == node() ->
        op = if action == :set_lock, do: "gl_set", else: "gl_del"
        stop({:before, op, [id], nil})
        {[{^site, ok}], []} = result = apply(:gen_server, :multi_call, args)
        stop({:gl_local, ok})
        result

      _ ->
        {replies, _} = result = apply(:gla_lock, :multi_call, args)
        stop({:before, "gl_reply", [Map.new(replies)], nil})
        stop(:after)
        result
    end
  end

  def effect("gl_monitor", :erlang, :monitor, [:process, {_, site}, [tag: tag]] = args, _) do
    stop({:before, "gl_contact", [site, tag], nil})
    apply(:erlang, :monitor, args)
  end

  def effect("gl_send", :erlang, :send, [{_, site}, {:"$gen_call", _, {action, id}}, _] = args, _) do
    # The caller can send to the remaining sites before its own server
    # decides. Keep the original caller, monitor and reply alias intact.
    result =
      if site == node() do
        true = :ets.insert_new(:gla_gates, {{self(), :local_lock}, args})
        :ok
      else
        apply(:erlang, :send, args)
      end

    stop({:gl_sent, if(action == :set_lock, do: :set, else: :del), id})
    result
  end

  # These argument checks precede any call to a scope or registrar.
  # The model runs them in the caller's turn, with no separate step.
  def effect(op, :global, f, [_, pid | _] = args, _)
      when op in ["gn_register", "gn_replace"] and not is_pid(pid),
      do: apply(:global, f, args)

  def effect(op, :global, f, [_, _, method] = args, _)
      when op in ["gn_register", "gn_replace"] and not is_function(method, 3) and
             not (is_tuple(method) and tuple_size(method) == 2 and
                    is_atom(elem(method, 0)) and is_atom(elem(method, 1))),
      do: apply(:global, f, args)

  def effect("gn_" <> _ = op, :global, f, args, loc) do
    args =
      case args do
        [name, pid, {mod, fun}] when mod != :global ->
          [name, pid, Function.capture(mod, fun, 3)]

        _ ->
          args
      end

    result =
      gated(op, args, loc, :global, fn ->
        args =
          case args do
            [name, pid, fun] when is_function(fun, 3) ->
              [name, pid, fn n, a, b -> resolve(fun, n, a, b) end]

            _ ->
              args
          end

        apply(:global, f, args)
      end)

    if f == :registered_names do
      for name <- Enum.drop(result, -1) do
        stop({:before, "gn_choice", [name], nil})
        stop(:after)
      end
    end

    result
  end

  def effect("pg_" <> _ = op, :pg, f, args, loc) do
    arity =
      case f do
        :start_link -> 1
        :which_groups -> 1
        fun when fun in [:join, :leave] -> 3
        _ -> 2
      end

    full = if length(args) == arity, do: args, else: [:pg | args]

    result =
      if f in [:join, :leave] and not local_members?(List.last(args)) do
        # As for :global above, let OTP raise before any observable call.
        apply(:pg, f, args)
      else
        gated(op, full, loc, :pg, fn -> apply(:pg, f, args) end)
      end

    # The model chooses one group at a time until only one is left.
    # Show the caller's actual order at those steps.
    if f == :which_groups do
      for group <- Enum.drop(result, -1) do
        stop({:before, "pg_choice", [group], nil})
        stop(:after)
      end
    end

    result
  end

  def effect("spawn", m, f, [fun], loc) when is_function(fun, 0) do
    gated("spawn", [fun], loc, fn ->
      apply(m, f, [fn -> run(fun, false) end])
    end)
  end

  # (a message that the script keeps until the trace says that it arrives)
  def effect(op, m, f, args, loc) when op in ["send", "cast", "reply"] do
    case stop({:before, op, args, loc}) do
      {:hold, receiver} -> kept(op, m, f, args, receiver)
      go -> gated(go, nil, fn -> apply(m, f, args) end)
    end
  end

  def effect(op, m, f, args, loc) do
    gated(op, args, loc, fn ->
      apply(m, f, args)
    end)
  end

  # (`receiver`: whose message it is in the trace. An alias does not say
  # whose it is. The message goes to the alias in the end, and is lost if that
  # has been taken away.)
  defp kept(op, m, f, args, receiver) do
    {to, message, result} =
      case {op, args} do
        {"send", [to, message]} -> {to, message, message}
        {"send", [to, message, _]} -> {to, message, :ok}
        {"cast", [to, request]} -> {to, {:"$gen_cast", request}, :ok}
        {"reply", [{to, tag}, reply]} -> {to, {tag, reply}, :ok}
      end

    # (as gen:reply/2: to the alias of a request that has one)
    by =
      case {op, args} do
        {"reply", [{_, [:alias | ref]}, _]} when is_reference(ref) -> ref
        {"reply", [{_, [[:alias | ref] | _]}, _]} when is_reference(ref) -> ref
        {"send", [ref | _]} when is_reference(ref) -> ref
        _ -> nil
      end

    pid =
      cond do
        is_pid(to) -> to
        is_atom(to) -> Process.whereis(to)
        is_reference(to) -> receiver
        match?({name, site} when is_atom(name) and site == node(), to) -> Process.whereis(elem(to, 0))
        true -> nil
      end

    if pid do
      at = :erlang.unique_integer([:monotonic])
      :ets.insert(:gla_gates, {{:held, at}, self(), pid, by || pid, message})
      stop({:held, at})
      result
    else
      # (nobody has the name: the call fails, or sends to nobody)
      gated(nil, nil, fn -> apply(m, f, args) end)
    end
  end

  defp local_members?(pid) when is_pid(pid), do: node(pid) == node()
  defp local_members?([]), do: true

  defp local_members?([pid | rest]) when is_pid(pid) and node(pid) == node() and is_list(rest),
    do: local_members?(rest)

  defp local_members?(_), do: false

  # A caller can rescue an error and go straight to another effect.
  # Keep the stop between them. An uncaught error that ends this step
  # must instead reach the agent as the process's death.
  defp gated(op, args, loc, tag \\ nil, fun), do: gated(stop({:before, op, args, loc}), tag, fun)

  defp gated(go, tag, fun) do
    ending = go == :ending

    try do
      fun.()
    catch
      kind, reason ->
        unless ending, do: stop(if(tag, do: {:raised, kind, reason}, else: :after))
        :erlang.raise(kind, reason, __STACKTRACE__)
    else
      result ->
        stop(if(tag, do: {tag, result}, else: :after))
        result
    end
  end

  defp resolve(fun, name, remote, local) do
    stop({:worker, {:resolver, name, remote, local}})

    # Compare the model's callback result, then let global:resolve_it/4
    # catch any exception itself, as it would without the stop.
    try do
      fun.(name, remote, local)
    catch
      kind, reason ->
        stop({:before, "ret", [if(kind == :throw, do: reason, else: :none)], nil})
        :erlang.raise(kind, reason, __STACKTRACE__)
    else
      result ->
        stop({:before, "ret", [result], nil})
        result
    end
  end

  # For a local request the trace of the spawn already stops the child.
  # On another node the agent first learns of it here.
  def worker(caller, f, args) do
    if node(caller) != node(), do: stop({:worker, caller})

    case f do
      :execute_cast ->
        run(fn -> apply(:erpc, f, args) end, false)

      :execute_call ->
        try do
          apply(:erpc, f, args)
        catch
          :exit, reply ->
            stop({:before, "ret", [reply], nil})
            :ets.insert(:gla_gates, {{self(), :reply}, reply})
            exit(reply)
        end
    end
  end

  # The name server of :global runs OTP's code as ever. This is a debug
  # function of :sys, which OTP calls in the server before it handles a
  # message and after it: the script's hold on the order in which the
  # server does what the trace has a step for (gn_class/1). In front of
  # such a message it waits until the script has let one of that kind
  # pass; all others it handles at once.
  def name_server(state, {:in, message}, _name) do
    class = gn_class(message)

    if class != nil and not :ets.member(:gla_gates, :gn_free) do
      :ets.insert(:gla_gates, {:gn_at, class})
      gn_wait(class)
      :ets.delete(:gla_gates, :gn_at)
      Process.put(:gla_class, class)
    end

    state
  end

  def name_server(state, event, _name) do
    case event do
      {:noreply, server} -> gn_known(server)
      {:out, _, _, server} -> gn_known(server)
      _ -> :ok
    end

    # (handled, and what the server has is there to be read)
    if class = Process.delete(:gla_class),
      do: :ets.update_counter(:gla_gates, {:gn_done, class}, 1, {{:gn_done, class}, 0})

    state
  end

  def gn_known(server) do
    keys = :maps.keys(elem(server, 2))
    known = for node <- keys, is_atom(node), do: node
    :ets.insert(:gla_gates, {:gn_known, :lists.sort(known)})
    # (the nodes with which it is about to exchange names)
    pending = for {:pending, node} <- keys, do: node
    :ets.insert(:gla_gates, {:gn_pending, pending})
  end

  # Has the messages of net_kernel about connections come through the
  # script's process (nodedowns/1), which the server gets them from as
  # soon as they are there, but for the end of the connections to `held`.
  # Run in the name server.
  def gn_nodes(server, held) do
    me = self()

    pid =
      spawn(fn ->
        :ok = :net_kernel.monitor_nodes(true, %{connection_id: true})
        send(me, {:gla_ready, self()})
        nodedowns(me, held)
      end)

    receive do
      {:gla_ready, ^pid} -> :ok
    end

    :ok = :net_kernel.monitor_nodes(false, %{connection_id: true})
    server
  end

  defp nodedowns(server, held) do
    receive do
      {:nodedown, node, _} = message ->
        if node in held,
          do: :ets.insert(:gla_gates, {{:gn_held, node}, message}),
          else: send(server, message)

      message ->
        send(server, message)
    end

    nodedowns(server, held)
  end

  # gen's own where/1, for a start that finds its name taken
  def where({:global, name}), do: effect("gn_lookup", :global, :whereis_name, [name], nil)
  def where({:via, mod, name}), do: mod.whereis_name(name)
  def where({:local, name}), do: :erlang.whereis(name)

  defp gn_wait(class) do
    case :ets.lookup(:gla_gates, {:gn_pass, class}) do
      [{_, n}] when n > 0 ->
        :ets.update_counter(:gla_gates, {:gn_pass, class}, -1)

      _ ->
        receive do
        after
          1 -> :ok
        end

        if not :ets.member(:gla_gates, :gn_free), do: gn_wait(class)
    end
  end

  # What a message to the name server is, when the trace has a step for
  # it. (Run in the server: it keeps what it has of an exchange of names in
  # its dictionary.)
  defp gn_class(message) do
    case message do
      {:nodedown, node, _} ->
        {:nodedown, node}

      # (a report that the server has had already changes nothing)
      {:lost_connection, a, creation, op, b} ->
        case :ets.lookup(:global_lost_connections, {a, b}) do
          [{_, {^creation, had, _}}] when op <= had -> nil
          _ -> {:lost_connection, a, b}
        end

      {:remove_connection, node} ->
        {:remove_connection, node}

      {:"$gen_call", _, {:register, name, pid, _}} ->
        {:write, name, pid}

      {:"$gen_call", _, {:unregister, name}} ->
        {:write, name, nil}

      {:DOWN, ref, :process, _, _} ->
        names =
          for {_, name} <- :ets.lookup(:global_pid_names, ref),
              [{_, _, _, ^ref}] <- [:ets.lookup(:global_names, name)],
              do: name

        case names do
          [name] -> {:down, name}
          _ -> nil
        end

      # The resolver of this node has decided: the server tells the other
      # node.
      {:"$gen_cast", {:exchange_ops, node, tag, _, _}} ->
        if :erlang.get({:sync_tag_my, node}) == tag, do: :decided

      # Both have: the server takes the names and the nodes.
      {:"$gen_cast", {:resolved, node, _, _, _, _, tag}} ->
        if :erlang.get({:sync_tag_my, node}) == tag and
             is_list(:erlang.get({:save_ops, node})),
           do: :apply

      {:"$gen_cast", {:new_nodes, _, _, _, _, _}} ->
        :apply

      _ ->
        nil
    end
  end

  # One timer of the process less. The row goes with the last one, and
  # the process is suspended again where it stops.
  def timer_over(pid) do
    if :ets.update_counter(:gla_gates, {pid, :timer}, -1, {{pid, :timer}, 1}) == 0,
      do: :ets.delete(:gla_gates, {pid, :timer})
  end

  # A server is started before all of the processes are known that its
  # argument names, as `{:pid, name}`: they are put in when it goes on.
  def init(arg, fun), do: init(arg, fun, :init)
  def sm_init(arg, fun), do: init(arg, fun, :sm_init)

  defp init(arg, fun, kind) do
    stop({:enter, kind, [arg]})
    [{_, pids}] = :ets.lookup(:gla_gates, :gla_given)
    result = fun.(given(arg, pids))
    stop({:before, "ret", [result], nil})
    result
  end

  defp given({:pid, name}, pids) when is_map_key(pids, name), do: :erlang.map_get(name, pids)

  defp given(t, pids) when is_tuple(t),
    do: :erlang.list_to_tuple(given(:erlang.tuple_to_list(t), pids))

  defp given([h | t], pids), do: [given(h, pids) | given(t, pids)]
  defp given(%{} = m, pids), do: :maps.from_list(given(:maps.to_list(m), pids))
  defp given(other, _pids), do: other

  def callback(name, args, fun) do
    stop({:enter, name, args})
    result = fun.()
    stop({:before, "ret", [result], nil})
    result
  end

  # a client, or a process that was started with a function
  def run(fun, keep) do
    result = fun.()
    stop({:before, "ret", [result], nil})
    if keep, do: receive(do: ({:gla_never, :sent} -> :ok))
    result
  end
end

defmodule GlaReplay.Agent do
  @compile [:no_bool_opt, :no_ssa_opt]

  # One on each node: lets one process of the scenario run at a time and
  # sees where it stops. The node has one scheduler and this process the
  # highest priority.
  def start do
    me = self()

    spawn(fn ->
      Process.register(self(), :gla_agent)
      Process.flag(:priority, :max)
      :ets.new(:gla_gates, [:named_table, :public])
      send(me, :gla_ready)

      loop(%{
        workers: %{},
        grants: %{},
        pending: %{},
        ahead: %{},
        born: [],
        dead: %{},
        barrier: 0,
        known: [],
        moved: false
      })
    end)

    receive do
      :gla_ready -> Process.whereis(:gla_agent)
    after
      5000 -> exit(:gla_agent_did_not_start)
    end
  end

  def ask(request) do
    ref = Process.monitor(:gla_agent)
    send(:gla_agent, {:ask, self(), ref, request})

    receive do
      {^ref, answer} -> answer
      {:DOWN, ^ref, _, _, reason} -> {:agent_down, reason}
    end
  end

  defp loop(s) do
    receive do
      {:ask, from, ref, request} ->
        {answer, s} = handle(request, s)
        send(from, {ref, answer})
        loop(s)

      other ->
        loop(note(other, s))
    end
  end

  # (what a client runs is said later: it can be given the pids of others)
  defp handle({:client, keep}, s) do
    pid =
      spawn(fn ->
        [{_, m, f, args}] = :ets.lookup(:gla_gates, {self(), :run})
        GlaReplay.Gate.run(fn -> apply(m, f, args) end, keep)
      end)

    {pid, control(pid, s)}
  end

  defp handle({:run, pid, m, f, args}, s),
    do: {:ets.insert(:gla_gates, {{pid, :run}, m, f, args}), s}

  # GenServer.start waits for init/1: a process of its own does it
  defp handle({:server, mod, fun, args}, s) do
    starter = spawn(fn -> apply(mod, fun, args) end)
    watch(starter)

    receive do
      {:trace, ^starter, :spawn, child, _} ->
        suspend(child)
        {child, control(child, s)}
    after
      5000 -> {:no_process, s}
    end
  end

  defp handle({:worker, caller, time}, s) do
    case Map.pop(s.workers, caller) do
      {nil, _} ->
        receive do
          {:at, _, _, {:worker, ^caller}} = message ->
            handle({:worker, caller, time}, note(message, s))
        after
          time -> {:no_worker, s}
        end

      {pid, workers} ->
        {pid, %{s | workers: workers}}
    end
  end

  defp handle({:given, pids}, s), do: {:ets.insert(:gla_gates, {:gla_given, pids}), s}

  defp handle({:local_lock, caller}, s) do
    case :ets.take(:gla_gates, {caller, :local_lock}) do
      [{_, args}] ->
        :ok = apply(:erlang, :send, args)
        # A system request from the same sender follows the lock
        # request. The actual reply goes straight to the caller.
        :sys.get_state(:global_name_server)
        {:ok, s}

      [] ->
        {:missing, s}
    end
  end

  # The script lets a message go that it has kept. Not ahead of one that the
  # same process sent to the same process before: the BEAM never does that.
  defp handle({:release, at}, s) do
    case :ets.lookup(:gla_gates, {:held, at}) do
      [{key, from, to, by, message}] ->
        case for [n] <- :ets.match(:gla_gates, {{:held, :"$1"}, from, to, :_, :_}), n < at, do: n do
          [] ->
            :ets.delete(:gla_gates, key)
            send(by, message)
            {:ok, s}

          _ ->
            {:behind, s}
        end

      [] ->
        {:missing, s}
    end
  end

  # a message that is kept to the end
  defp handle({:held, at}, s) do
    [{_, _, _, _, message}] = :ets.lookup(:gla_gates, {:held, at})
    {message, s}
  end

  # which messages of one process to another are still kept (for one that
  # has ended none matters)
  defp handle({:kept, from, to}, s),
    do:
      {for([n] <- :ets.match(:gla_gates, {{:held, :"$1"}, from, to, :_, :_}), Process.alive?(to), do: n),
       s}

  defp handle({:pause_scope, pid}, s) do
    suspend(pid)
    {:ok, s}
  end

  defp handle({:resume_scope, scope}, s) do
    resume(Process.whereis(scope))
    {:ok, s}
  end

  defp handle({:membership, scope}, s) do
    resume(Process.whereis(scope))
    # After the wire barrier, let the scope handle the packet before
    # reading its ETS table or releasing another update.
    :sys.get_state(scope)

    groups =
      for group <- :pg.which_groups(scope), into: %{}, do: {group, :pg.get_members(scope, group)}

    {groups, s}
  end

  # A scope must run through init and its protocol without being suspended
  # as a user spawn. Its caller is stopped on both sides of start_link.
  defp handle({:scope, pid, trace}, s) do
    if trace, do: watch(pid), else: :erlang.trace(pid, false, [:procs, :set_on_spawn])
    {:ok, s}
  end

  defp handle({:register, pid, name}, s), do: {Process.register(pid, name), s}

  # Lets `pid` go on from where it stopped and says where it stops next:
  # {:stop, what}, :waiting (in a receive, if `wait` says that it may), or
  # {:dead, reason}; with the processes that were started meanwhile.
  defp handle({:go, pid, value, wait, time}, s) do
    s = drain(s)

    # (a process that is not suspended, for its timer, went on when what
    # it waited for came, and has stopped)
    {ahead, all} = Map.pop(s.ahead, pid)
    s = %{s | ahead: all}

    cond do
      s.dead[pid] != nil ->
        {{{:dead, elem(s.dead[pid], 0)}, []}, s}

      ahead != nil ->
        {{{:stop, ahead}, Enum.reverse(s.born)}, %{s | born: []}}

      true ->
        if k = s.pending[pid], do: :ets.insert(:gla_gates, {{pid, :go}, k, value})
        resume(pid)
        until = :erlang.monotonic_time(:millisecond) + time
        {result, s} = run(pid, wait, until, 0, %{s | pending: Map.delete(s.pending, pid)})
        {{result, Enum.reverse(s.born)}, %{s | born: []}}
    end
  end

  # (a process that is suspended takes in the signals that have come)
  defp handle({:info, pid}, s) do
    info = Process.info(pid, [:messages, :links, :monitored_by, :trap_exit])
    s = drain(s)

    case s.dead[pid] do
      nil when info != nil ->
        {{:alive, Map.new(info)}, s}

      nil ->
        {{:dead, :unknown}, s}

      {reason} ->
        # An erpc worker exits with its answer ({ref, :return, value}).
        # A model can have that reason or, with the answer as the
        # worker's return value, a normal end: the script takes either
        # (GlaReplay.Main.settle/2).
        case :ets.lookup(:gla_gates, {pid, :reply}) do
          [{_, ^reason}] -> {{:dead, {:"$erpc_reply", reason}}, s}
          _ -> {{:dead, reason}, s}
        end
    end
  end

  defp handle({:mailbox, pid}, s) do
    case handle({:info, pid}, s) do
      {{:alive, info}, s} ->
        messages = Enum.map(info.messages, &message(pid, &1))
        {{:alive, %{info | messages: messages}}, s}

      other ->
        other
    end
  end

  # how much is left of a timer (false: it has fired), and whether its
  # message is in the mailbox
  defp handle({:timer, pid, ref}, s) do
    left = :erlang.read_timer(ref)

    messages =
      case Process.info(pid, :messages) do
        {:messages, messages} -> messages
        nil -> []
      end

    {{left, for({:timeout, ^ref, message} <- messages, do: message)}, s}
  end

  # A timer has fired. If it was the last one, the process is suspended
  # where it is.
  defp handle({:timer_over, pid}, s) do
    GlaReplay.Gate.timer_over(pid)
    # (at the gate it has been sleeping 1 ms at a time, Gate.spin/1. A
    # process that is suspended in such a sleep does not always wake up
    # after it goes on again: first let it see that the row is gone.)
    if s.pending[pid], do: awake(pid)
    still(pid)
    {:ok, s}
  end

  defp handle({:timeouts, pid}, s) do
    {:messages, messages} = Process.info(pid, :messages)
    {length(for {:timeout, ref, _} when is_reference(ref) <- messages, do: ref), s}
  end

  defp handle({:barrier, n, time}, s) when s.barrier < n do
    receive do
      {:gla_barrier, ^n} -> {:ok, %{s | barrier: n}}
    after
      time -> {:timeout, s}
    end
  end

  defp handle({:barrier, _n, _time}, s), do: {:ok, s}

  defp handle(:global_names, s) do
    {Map.new(:global.registered_names(), fn name -> {name, :global.whereis_name(name)} end), s}
  end

  defp handle(:nodes, s), do: {:erlang.nodes(:connected), s}

  # Puts the hold into the name server and stops the process that begins
  # an exchange of names (its "locker"): false while the server has
  # something to do.
  defp handle({:hold_name_server, nodes, held}, s) do
    server = :sys.get_state(:global_name_server)
    known = for node <- Map.keys(elem(server, 2)), is_atom(node), do: node

    if Enum.sort(known) == Enum.sort(nodes) and elem(server, 4) == [] and
         :ets.lookup(:global_locks, :global) == [] do
      :ok =
        :sys.install(
          :global_name_server,
          {:gla_replay, &GlaReplay.Gate.name_server/3, nil}
        )

      if held != [],
        do: :sys.replace_state(:global_name_server, &GlaReplay.Gate.gn_nodes(&1, held))

      GlaReplay.Gate.gn_known(server)
      locker = :global.get_locker()
      GlaReplay.Locker.start(locker)
      {true, Map.put(s, :locker, locker)}
    else
      {false, s}
    end
  end

  defp handle(:held, s), do: {held(s), s}

  # what the name server of this node has, and which message it is held at
  defp handle(:name_server, s) do
    held = held(s)
    [{_, known}] = :ets.lookup(:gla_gates, :gn_known)
    at = for {_, class} <- :ets.lookup(:gla_gates, :gn_at), do: class
    {:messages, messages} = Process.info(Process.whereis(:global_name_server), :messages)

    downs =
      for({:nodedown, node} <- at, do: node) ++
        for({:nodedown, node, _} <- messages, do: node) ++
        for {{:gn_held, node}, _} <- :ets.tab2list(:gla_gates), do: node

    # (those the trace has no step for: they pass)
    quiet =
      for {{:gn_pass, {:nodedown, node}}, n} when n > 0 <- :ets.tab2list(:gla_gates),
          _ <- 1..n,
          do: node

    # (processes whose end it has still to handle)
    ended =
      for({:DOWN, _, :process, pid, _} <- messages, do: pid) ++
        for {:down, name} <- at, {_, pid, _, _} <- :ets.lookup(:global_names, name), do: pid

    names = for {name, pid, _, _} <- :ets.tab2list(:global_names), into: %{}, do: {name, pid}
    locked = :ets.lookup(:global_locks, :global) != []

    # The process that exchanges names: whether it has the lock and waits
    # for its server, whether it is done (GlaReplay.Locker), and the nodes
    # whose own such process has told it that it has the lock here.
    [{_, pending}] = :ets.lookup(:gla_gates, :gn_pending)
    {_, f, _} = with {_, at} <- Process.info(s.locker, :current_function), do: at
    {_, told} = Process.info(s.locker, :messages)

    told =
      for m <- told, is_tuple(m), elem(m, 0) == :lock_set, elem(m, 2), do: node(elem(m, 1))

    mine =
      for {_, _, holders} <- :ets.lookup(:global_locks, :global),
          {pid, _} <- holders,
          pid == s.locker,
          do: true

    {%{
       holds: mine != [] and f in [:lock_is_set, :wait_cancel_lock],
       done: :ets.member(:gla_gates, :gn_locker_done),
       pending: pending,
       told: told,
       ended: ended,
       known: known,
       names: names,
       at: at,
       held: held,
       downs: downs -- quiet,
       locked: locked
     }, s}
  end

  # The name server may handle one such message. How many it has handled
  # until now.
  defp handle({:gn_pass, class}, s) do
    done = done(class)
    :ets.update_counter(:gla_gates, {:gn_pass, class}, 1, {{:gn_pass, class}, 0})
    {done, %{s | grants: Map.update(s.grants, class, 1, &(&1 + 1))}}
  end

  defp handle({:gn_done, class}, s) do
    at = for {_, class} <- :ets.lookup(:gla_gates, :gn_at), do: class
    {{done(class), at}, s}
  end

  # The nodedown that was kept back comes to the name server.
  defp handle({:give_nodedown, node}, s) do
    case :ets.take(:gla_gates, {:gn_held, node}) do
      [{_, message}] -> {true, tap(s, fn _ -> send(:global_name_server, message) end)}
      [] -> {false, s}
    end
  end

  defp handle({:locker, what}, s), do: {GlaReplay.Locker.ask(what), s}

  # everybody may run: for a trace that ends with processes that wait for
  # ever
  defp handle(:release, s) do
    if is_map_key(s, :locker) do
      :ets.insert(:gla_gates, {:gn_free, true})
      GlaReplay.Locker.ask(:free)
    end

    s = drain(s)

    for pid <- s.known, not is_map_key(s.dead, pid) do
      if k = s.pending[pid], do: :ets.insert(:gla_gates, {{pid, :go}, k, nil})
      resume(pid)
    end

    {:ok, %{s | pending: %{}, moved: false}}
  end

  defp handle(:moved, s), do: {s.moved, s}

  # :erpc and both multicalls monitor with a tag of their own: what
  # they get is {tag, ref, :process, who, reason}, in the model too, and
  # it is compared as it is. Only the answer to a spawn request that was
  # lost with the connection is told apart here, by the requests we saw.
  defp message(pid, {tag, ref, :error, :noconnection} = m) do
    case :ets.lookup(:gla_gates, {pid, tag, ref}) do
      [{_, site}] when site != :monitor -> {:spawn_reply, ref, :error, :noconnection, site}
      [{_, :monitor}] -> m
      [] -> m
    end
  end

  defp message(_, m), do: m

  # Seeing gn_at alone is not enough: a pass (e.g. for a quiet
  # nodedown) can already be on its way. Only this agent grants passes.
  # The server clears gn_at before it increments done. If it is at this
  # class after all grants have completed, only a new pass can move it.
  defp held(s) do
    with [{_, class}] <- :ets.lookup(:gla_gates, :gn_at),
         true <- done(class) == Map.get(s.grants, class, 0),
         [{_, ^class}] <- :ets.lookup(:gla_gates, :gn_at) do
      class
    else
      _ -> nil
    end
  end

  defp done(class) do
    case :ets.lookup(:gla_gates, {:gn_done, class}) do
      [{_, n}] -> n
      [] -> 0
    end
  end

  defp run(pid, wait, until, quiet, s) do
    receive do
      {:at, ^pid, k, what} ->
        still(pid)
        {{:stop, what}, drain(%{s | pending: Map.put(s.pending, pid, k)})}

      {:DOWN, _, :process, ^pid, reason} ->
        {{:dead, reason}, drain(%{s | dead: Map.put(s.dead, pid, {reason})})}

      {:trace, _, :spawn, _, _} = message ->
        run(pid, wait, until, 0, note(message, s))

      {:gla_barrier, _} = message ->
        run(pid, wait, until, quiet, note(message, s))

      {:trace, _, _, _} ->
        run(pid, wait, until, quiet, s)

      {:trace, _, _, _, _} ->
        run(pid, wait, until, quiet, s)
    after
      1 ->
        waits? = Process.info(pid, :status) == {:status, :waiting} and not loading?(pid)

        cond do
          # A start can wait for code loading before it spawns. Only
          # the wait after the spawn can be for the child's init.
          waits? and quiet >= 5 and (wait == true or (wait == :child and s.born != [])) ->
            still(pid)
            {:waiting, s}

          :erlang.monotonic_time(:millisecond) > until ->
            still(pid)
            {{:late, Process.info(pid, :current_stacktrace)}, s}

          true ->
            run(pid, wait, until, if(waits?, do: quiet + 1, else: 0), s)
        end
    end
  end

  # A process that calls a module for the first time waits for the code
  # server of its node, which can take long on a busy machine. That is
  # not the receive of the program that the step is about: a process
  # taken for waiting there would be left in the middle of its call.
  defp loading?(pid) do
    case Process.info(pid, :current_stacktrace) do
      {:current_stacktrace, frames} ->
        Enum.any?(frames, fn {m, _, _, _} -> m in [:code_server, :error_handler, :code] end)

      _ ->
        false
    end
  end

  defp drain(s) do
    receive do
      {:DOWN, _, :process, _, _} = message -> drain(note(message, s))
      {:trace, _, :spawn, _, _} = message -> drain(note(message, s))
    after
      0 -> s
    end
  end

  defp note({:trace, _, :spawn, child, mfa}, s) do
    if helper?(mfa) do
      s
    else
      suspend(child)
      s = control(child, s)
      %{s | born: [child | s.born]}
    end
  end

  defp note({:DOWN, _, :process, pid, reason}, s),
    do: %{s | dead: Map.put(s.dead, pid, {reason}), moved: true}

  defp note({:gla_barrier, n}, s), do: %{s | barrier: n}

  defp note({:at, pid, k, {:worker, caller}}, s) do
    s = control(pid, s)
    %{s | workers: Map.put(s.workers, caller, pid), pending: Map.put(s.pending, pid, k)}
  end

  defp note({:at, pid, k, what}, s) do
    still(pid)

    %{
      s
      | pending: Map.put(s.pending, pid, k),
        ahead: Map.put(s.ahead, pid, what),
        moved: true
    }
  end

  defp note(_, s), do: s

  # the helper of proc_lib:stop/3, which is no process of the program
  defp helper?({:erlang, :apply, [f, _]}) when is_function(f),
    do: :erlang.fun_info(f, :module) == {:module, :proc_lib}

  defp helper?(_), do: false

  defp control(pid, s) do
    suspend(pid)
    watch(pid)
    Process.monitor(pid)
    %{s | known: [pid | s.known]}
  end

  defp watch(pid) do
    :erlang.trace(pid, true, [:procs, :set_on_spawn])
  catch
    _, _ -> :ok
  end

  # OTP 29 stops the timers of a process that is suspended, and OTP 28
  # does not. So that both do the same, a process with a timer waits at
  # the gate (Gate.spin/1), or in its receive, and is not suspended.
  defp still(pid) do
    unless :ets.member(:gla_gates, {pid, :timer}), do: suspend(pid)
  end

  defp awake(pid) do
    if not :ets.member(:gla_gates, {pid, :timer}) and
         Process.info(pid, :status) == {:status, :waiting} do
      receive do
      after
        1 -> awake(pid)
      end
    end
  end

  defp suspend(pid) do
    :erlang.suspend_process(pid, [:unless_suspending])
  catch
    _, _ -> :ok
  end

  defp resume(pid) do
    :erlang.resume_process(pid)
  catch
    _, _ -> :ok
  end
end

defmodule GlaReplay.Locker do
  # Holds the process with which the name server of :global exchanges names
  # (its "locker"). It goes on when the script says so, for one exchange:
  # it takes its locks, waits for its server, and asks each node to delete
  # its lock, the one with the greatest name last. After the answer to that
  # last request it would begin the next exchange at once, with any node
  # that waits for one. So it is stopped again while it waits for that
  # answer. (A trace of its calls tells when: OTP's code is not changed.
  # This process has the highest priority on a node with one scheduler, so
  # it comes before the answer.) A last request to a node that is not
  # connected has made its connection, or waits for it, when that happens.
  def start(locker) do
    me = self()

    spawn(fn ->
      Process.register(self(), :gla_locker)
      Process.flag(:priority, :max)
      :erlang.suspend_process(locker)
      1 = :erlang.trace(locker, true, [:call])
      1 = :erlang.trace_pattern({:global, :del_lock, 2}, true, [:local])
      send(me, :gla_locker_held)
      loop(locker, true)
    end)

    receive do
      :gla_locker_held -> :ok
    after
      5000 -> exit(:gla_locker_did_not_start)
    end
  end

  # :go, :stop, or :free: from now on it is not stopped any more
  def ask(what) do
    ref = make_ref()
    send(:gla_locker, {what, self(), ref})
    receive do: ({^ref, answer} -> answer)
  end

  defp loop(locker, stopped) do
    receive do
      {:stop, from, ref} ->
        if not stopped, do: :erlang.suspend_process(locker)
        send(from, {ref, :ok})
        loop(locker, true)

      {what, from, ref} ->
        :ets.delete(:gla_gates, :gn_locker_done)
        if what == :free, do: :erlang.trace(locker, false, [:call])
        if stopped, do: :erlang.resume_process(locker)
        send(from, {ref, :ok})
        loop(locker, false)

      {:trace, ^locker, :call, _} ->
        loop(locker, stopped or stop(locker))
    end
  end

  defp stop(locker) do
    {_, stack} = Process.info(locker, :current_stacktrace)

    case for({:global, f, _, _} <- stack, do: f) do
      # (these have another request to make, or have not got their locks)
      [:del_lock, f | _] when f not in [:delete_global_lock, :lock_nodes_safely, :lock_is_set] ->
        if Process.info(locker, :status) == {:status, :waiting} do
          :erlang.suspend_process(locker)
          :ets.insert(:gla_gates, {:gn_locker_done, true})
          true
        else
          receive(after: (1 -> stop(locker)))
        end

      _ ->
        false
    end
  end
end

defmodule GlaReplay.Instrument do
  @compile [:no_bool_opt, :no_ssa_opt]

  # Puts the stops of GlaReplay.Gate into a compiled module, in its
  # Erlang form. `gates`: the functions before whose calls a process
  # stops, `{module, function, arity} => operation`.
  @servers [GenServer, :gen_server, :gen_statem]
  @callbacks [
    init: 1,
    handle_call: 3,
    handle_cast: 2,
    handle_info: 2,
    handle_continue: 2,
    terminate: 2,
    terminate: 3,
    handle_event: 4
  ]

  # Leave the nodes' own supervisors alone. Only starts in scenario
  # code use these copies of the installed modules.
  def supervisors(gates) do
    server =
      Map.merge(gates, %{
        {:gen_server, :start_link, 3} => "start",
        {:gen_server, :start_link, 4} => "start"
      })

    for {mod, copy, calls} <- [
          {Supervisor, GlaReplay.Supervisor, starts(:supervisor, :gla_supervisor)},
          {:supervisor, :gla_supervisor, server}
        ] do
      {^mod, beam, _} = :code.get_object_code(mod)
      {copy, module(mod, beam, calls, copy)}
    end
  end

  def starts(mod, copy) do
    for arity <- [2, 3], into: %{}, do: {{mod, :start_link, arity}, {copy, :start_link}}
  end

  # Only redirect wrappers the program actually imports. Keep the
  # installed release's argument checks and handling of errors.
  def wrappers(modules, gates) do
    imports =
      for {mod, beam} <- modules, reduce: MapSet.new() do
        set ->
          {:ok, {^mod, [imports: calls]}} = :beam_lib.chunks(beam, [:imports])
          MapSet.union(set, MapSet.new(calls))
      end

    for {mod, copy, calls} <- [
          {:rpc, :gla_rpc, [:call, :cast, :multicall, :async_call, :yield, :nb_yield]},
          {GenServer, GlaReplay.GenServer, [:abcast]},
          {:gen_server, :gla_abcast, [:abcast]}
        ],
        redirects =
          for({m, f, _} = key <- imports, m == mod, f in calls, into: %{}, do: {key, {copy, f}}),
        map_size(redirects) > 0 do
      {^mod, beam, _} = :code.get_object_code(mod)
      # The rpc wrapper delegates to the instrumented erpc copy.
      calls =
        if mod == :rpc, do: Map.filter(gates, fn {{m, _, _}, _} -> m == :erpc end), else: gates

      {{copy, module(mod, beam, calls, copy)}, redirects}
    end
  end

  # Use the installed OTP protocols. Only calls in the program go
  # through these copies, never the peers' own calls.
  def protocols(steps, gates) do
    for {op, mod, copy, calls} <- [
          {"erpc", :erpc, :gla_erpc,
           [:call, :cast, :send_request, :receive_response, :wait_response, :multicall]},
          {"alias", :gen_server, :gla_multi, [:multi_call]}
        ],
        Enum.any?(steps, fn
          %{op: ^op, loc: nil} -> true
          %{op: "make_ref", loc: nil} when mod == :erpc -> true
          _ -> false
        end) do
      {^mod, beam, _} = :code.get_object_code(mod)

      redirects =
        for {f, arity} <- mod.module_info(:exports),
            f in calls,
            into: %{},
            do: {{mod, f, arity}, {copy, f}}

      redirects =
        if mod == :gen_server do
          Map.merge(
            redirects,
            for(n <- 2..4, into: %{}, do: {{GenServer, :multi_call, n}, {copy, :multi_call}})
          )
        else
          redirects
        end

      calls =
        case mod do
          :erpc -> Map.put(gates, {:erlang, :spawn_request, 5}, "erpc")
          :gen_server -> Map.put(gates, {:erlang, :monitor, 3}, "multi_monitor")
        end

      {{copy, module(mod, beam, calls, copy)}, redirects}
    end
  end

  def global(steps) do
    if Enum.any?(steps, &(match?(%{op: "gl_" <> _}, &1) or match?(%{op: "gn_lookup"}, &1))) do
      {:global, global, _} = :code.get_object_code(:global)
      {:gen_server, server, _} = :code.get_object_code(:gen_server)

      calls = %{
        {:erlang, :nodes, 0} => "nodes",
        {:ets, :lookup, 2} => "gl_available",
        {:gen_server, :multi_call, 3} => "gl_call"
      }

      send = %{{:erlang, :monitor, 3} => "gl_monitor", {:erlang, :send, 3} => "gl_send"}

      beams = [
        {:gla_global, module(:global, global, calls, :gla_global)},
        {:gla_lock, module(:gen_server, server, send, :gla_lock)}
      ]

      redirects =
        for {f, arity} <- :global.module_info(:exports),
            f in [:set_lock, :del_lock, :trans, :send],
            into: %{},
            do: {{:global, f, arity}, {:gla_global, f}}

      {beams, redirects}
    else
      {[], %{}}
    end
  end

  # A server that is started under a global name registers itself in
  # OTP's gen module, before its init/1. The nodes get that module with
  # stops at these calls and nothing else changed.
  def gen do
    {:gen, beam, _} = :code.get_object_code(:gen)

    gates = %{
      {:global, :register_name, 2} => "gn_register",
      {:global, :unregister_name, 1} => "gn_remove",
      where: true
    }

    {:gen, module(:gen, beam, gates)}
  end

  def module(mod, beam, gates), do: module(mod, beam, gates, mod)

  defp module(mod, beam, gates, copy) do
    {:ok, {_, [debug_info: {:debug_info_v1, backend, data}]}} =
      :beam_lib.chunks(beam, [:debug_info])

    {:ok, forms} = backend.debug_info(:erlang_v1, mod, data, [])

    behaviours =
      for {:attribute, _, key, value} <- forms, key in [:behaviour, :behavior], do: value

    exported = List.flatten(for {:attribute, _, :export, list} <- forms, do: list)

    callbacks =
      cond do
        :gen_statem in behaviours ->
          states =
            for {f, 3} <- exported,
                {:handle_event, 4} not in exported,
                f not in [:terminate, :format_status],
                do: {f, 3}

          [:statem | Enum.filter(@callbacks, &(&1 in exported)) ++ states]

        Enum.any?(behaviours, &(&1 in @servers)) ->
          Enum.filter(@callbacks, &(&1 in exported))

        true ->
          []
      end

    Process.put(:gla_file, "nofile")
    Process.put(:gla_supervisor, mod == :supervisor)
    # This also makes BIF calls explicit, including the reference in
    # the default value of a supervisor record field.
    forms =
      if mod in [:supervisor, :erpc, :gen_server, :global],
        do: :erl_expand_records.module(forms, []),
        else: forms

    forms =
      Enum.flat_map(forms, fn
        {:attribute, a, :module, ^mod} ->
          [{:attribute, a, :module, copy}]

        {:function, _, name, _, _} = fun when copy == :gla_lock and name != :mc_send ->
          [fun]

        {:function, _, name, _, _} = fun
        when copy == :gen and name not in [:register_name, :unregister_name] ->
          [fun]

        # global:send/2 looks up the pid before the send. The name
        # can be replaced between these two operations.
        {:function, _, :send, 2, _} = fun when copy == :gla_global ->
          form(fun, %{global_send: true}, callbacks)

        {:function, _, name, _, _} = fun
        when copy == :gla_global and
               name not in [
                 :set_lock,
                 :del_lock,
                 :trans,
                 :set_lock_on_nodes,
                 :can_set_lock,
                 :check_replies
               ] ->
          [fun]

        {:function, _, name, _, _} = fun
        when copy in [:gla_abcast, GlaReplay.GenServer] and
               name not in [:abcast, :do_abcast, :do_send] ->
          [fun]

        # multi_call also unaliases in its after clause, after mc_recv
        # has already done so. Leave the cleanup alone.
        {:function, _, :multi_call, 4, _} = fun when copy == :gla_multi ->
          form(fun, Map.delete(gates, {:erlang, :unalias, 1}), callbacks)

        {:function, _, name, _, _} = fun
        when copy == :gla_multi and
               name not in [:multi_call, :mc_send, :mc_recv, :mc_recv_tmo, :mc_cancel_timer] ->
          [fun]

        other ->
          form(other, gates, callbacks)
      end)

    {:ok, ^copy, code} = :compile.noenv_forms(forms, [:nowarn_unused_vars])
    code
  end

  defp form({:attribute, _, :file, {file, _}} = form, _gates, _callbacks) do
    Process.put(
      :gla_file,
      if(Process.get(:gla_supervisor), do: Path.basename(to_string(file)), else: to_string(file))
    )

    [form]
  end

  defp form({:function, a, name, arity, clauses}, gates, callbacks) do
    clauses = walk(clauses, gates, callbacks)

    if {name, arity} in callbacks do
      vars = for i <- 1..arity, do: {:var, a, :"GlaV#{i}"}
      inner = {:call, a, {:atom, a, own(name)}, vars}
      params = if name == :init, do: vars, else: []
      fun = {:fun, a, {:clauses, [{:clause, a, params, [], [inner]}]}}

      to =
        cond do
          name == :init and :statem in callbacks ->
            {:sm_init, vars}

          name == :init ->
            {:init, vars}

          :statem in callbacks and arity == 3 and name != :terminate ->
            [type, message, data] = vars

            {:callback,
             [{:atom, a, :handle_event}, list([type, message, {:atom, a, name}, data], a)]}

          true ->
            {:callback, [{:atom, a, name}, list(vars, a)]}
        end

      body =
        {:call, a, {:remote, a, {:atom, a, GlaReplay.Gate}, {:atom, a, elem(to, 0)}},
         elem(to, 1) ++ [fun]}

      [
        {:function, a, own(name), arity, clauses},
        {:function, a, name, arity, [{:clause, a, vars, [], [body]}]}
      ]
    else
      [{:function, a, name, arity, clauses}]
    end
  end

  defp form(form, _gates, _callbacks), do: [form]

  defp own(name), do: :"gla own #{name}"

  defp walk({:call, a, {:remote, _, {:atom, _, m}, {:atom, _, f}} = to, args}, gates, cbs) do
    args = walk(args, gates, cbs)

    args =
      if Process.get(:gla_supervisor) and {m, f} == {:gen_server, :start_link} do
        Enum.map(args, fn
          {:atom, pos, :supervisor} -> {:atom, pos, :gla_supervisor}
          arg -> arg
        end)
      else
        args
      end

    case gates[{m, f, length(args)}] || gates[{m, :_, :_}] do
      nil -> {:call, a, to, args}
      {mod, fun} -> {:call, a, {:remote, a, {:atom, a, mod}, {:atom, a, fun}}, args}
      op -> gate(op, m, f, args, a)
    end
  end

  defp walk({:call, a, {:atom, _, :whereis_name}, [name]}, %{global_send: true}, _cbs),
    do: gate("gn_lookup", :global, :whereis_name, [name], a)

  defp walk({:call, a, {:atom, _, :where}, [_] = args}, %{where: true} = gates, cbs) do
    {:call, a, {:remote, a, {:atom, a, GlaReplay.Gate}, {:atom, a, :where}},
     walk(args, gates, cbs)}
  end

  defp walk({:call, a, {:atom, b, name}, args}, gates, cbs) do
    name = if {name, length(args)} in cbs, do: own(name), else: name
    {:call, a, {:atom, b, name}, walk(args, gates, cbs)}
  end

  defp walk({:op, a, :!, to, message}, gates, cbs),
    do: gate("send", :erlang, :send, walk([to, message], gates, cbs), a)

  defp walk({:receive, a, clauses}, gates, cbs),
    do: {:block, a, [stop("receive", a), {:receive, a, walk(clauses, gates, cbs)}]}

  defp walk({:receive, a, clauses, time, body}, gates, cbs) do
    receive_ =
      {:receive, a, walk(clauses, gates, cbs), walk(time, gates, cbs),
       [stop("timed_out", a) | walk(body, gates, cbs)]}

    {:block, a, [stop("receive", a), receive_]}
  end

  defp walk(form, gates, cbs) when is_tuple(form),
    do: form |> Tuple.to_list() |> walk(gates, cbs) |> List.to_tuple()

  defp walk([h | t], gates, cbs), do: [walk(h, gates, cbs) | walk(t, gates, cbs)]
  defp walk(other, _gates, _cbs), do: other

  defp gate(op, m, f, args, a) do
    {:call, a, {:remote, a, {:atom, a, GlaReplay.Gate}, {:atom, a, :effect}},
     [text(op, a), {:atom, a, m}, {:atom, a, f}, list(args, a), loc(a)]}
  end

  defp stop(op, a) do
    what = {:tuple, a, [{:atom, a, :before}, text(op, a), {nil, a}, loc(a)]}
    {:call, a, {:remote, a, {:atom, a, GlaReplay.Gate}, {:atom, a, :stop}}, [what]}
  end

  defp loc(a), do: text("#{Process.get(:gla_file)}:#{:erl_anno.line(a)}", a)

  defp text(s, a),
    do: {:bin, a, [{:bin_element, a, {:string, a, to_charlist(s)}, :default, :default}]}

  defp list(items, a), do: Enum.reduce(Enum.reverse(items), {nil, a}, &{:cons, a, &1, &2})
end

defmodule GlaReplay.Wire do
  @compile [:no_bool_opt, :no_ssa_opt]

  # The connections between the nodes go through this process. Two nodes
  # that connect do it as ever; what they send each other afterwards is
  # kept here, in its order, until the trace says that it arrives. What is
  # kept when the connection ends is lost, as on a wire.
  import Bitwise

  # Asked for by each node when they connect, and taken out on the way: the
  # cache of atoms and the cutting of large messages, which would hide what
  # a packet is, and the signals of OTP 28 for messages with a priority.
  @hidden 0x2000 ||| 0x800000 ||| 0x20 <<< 32

  # Every program of the machine can connect to the ports of this process.
  # So it looks into nothing before the node on the other side has accepted
  # the connection ("a", behind the check of the cookie): what it decodes
  # comes from two nodes that have authenticated each other. What is too
  # long, or not what the protocol has, ends that connection and no other.
  @longest_frame 1024
  @longest_packet 0x20000000

  def start(shared) do
    me = self()

    pid =
      spawn_link(fn ->
        loop(%{
          me: me,
          shared: shared,
          registrars: [],
          keep: [],
          ports: %{},
          creations: %{},
          listeners: %{},
          allow: [],
          conns: [],
          pids: %{},
          refs: %{},
          reported: %{},
          scopes: []
        })
      end)

    Process.register(pid, __MODULE__)
    pid
  end

  def ask(request, time \\ 30_000) do
    ref = make_ref()
    send(__MODULE__, {:ask, self(), ref, request})

    receive do
      {^ref, answer} -> answer
    after
      time -> {:error, "the script's own connections did not answer"}
    end
  end

  # a port that the node `from` connects to when it wants `to`
  def listen(from, to) do
    {:ok, l} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}, nodelay: true])
    {:ok, port} = :inet.port(l)
    wire = Process.whereis(__MODULE__)
    pid = spawn(fn -> accept(l, wire, from, to) end)
    :ok = :gen_tcp.controlling_process(l, pid)
    send(wire, {:listener, from, pid})
    port
  end

  # (the port is closed when this process ends: with the script, or when
  # the node it was made for stops)
  defp accept(l, wire, from, to) do
    Process.link(wire)
    accepting(l, wire, from, to)
  end

  defp accepting(l, wire, from, to) do
    with {:ok, s} <- :gen_tcp.accept(l),
         :ok <- :gen_tcp.controlling_process(s, wire),
         do: send(wire, {:accepted, s, from, to})

    accepting(l, wire, from, to)
  end

  defp loop(s) do
    receive do
      {:ask, from, ref, request} ->
        {answer, s} = handle(request, s)
        send(from, {ref, answer})
        loop(s)

      other ->
        loop(event(other, s))
    end
  end

  # A dial while a peer is down must fail now. Holding the handshake
  # for the next boot would let a message survive the stop.
  defp event({:accepted, socket, from, to}, s)
       when not is_map_key(s.ports, from) or not is_map_key(s.ports, to) do
    :gen_tcp.close(socket)
    s
  end

  defp event({:accepted, socket, from, to}, s) do
    conn = %{
      id: make_ref(),
      a: from,
      b: to,
      sa: socket,
      sb: nil,
      up: false,
      reader: nil,
      qa: [],
      qb: []
    }

    start_allowed(%{s | conns: s.conns ++ [conn]})
  end

  # The node has accepted: packets of the other side are read from now on,
  # if it has sent none before.
  defp event({:hello, id, :b, <<"a", _::binary>> = frame}, s) do
    with %{reader: reader} = c when reader != nil <- Enum.find(s.conns, &(&1.id == id)),
         :ok <- go_on(reader) do
      :gen_tcp.send(c.sa, [<<byte_size(frame)::16>>, frame])
      update(s, id, &%{&1 | up: true})
    else
      _ -> event({:closed, id}, s)
    end
  end

  # (sides: :a is the node that connects, qa what it has sent)
  defp event({:hello, id, side, frame}, s) do
    update(s, id, fn c ->
      frame = plain(frame)
      :gen_tcp.send(other(c, side), [<<byte_size(frame)::16>>, frame])
      c
    end)
  end

  # (the sign of life of an idle connection)
  defp event({:packet, id, side, <<>>}, s),
    do: update(s, id, fn c -> :gen_tcp.send(other(c, side), <<0::32>>) && c end)

  defp event({:packet, id, side, bytes}, s) do
    with %{up: true} = c <- Enum.find(s.conns, &(&1.id == id)),
         {:ok, packet} <- read(bytes) do
      s = if is_reference(packet.ref), do: put_in(s.refs[packet.ref], packet.from), else: s
      to = if side == :a, do: c.b, else: c.a
      packet = %{packet | stale: stale?(packet, s.creations[to])}
      from = if side == :a, do: c.a, else: c.b
      packet = if s.shared and packet.from in s.registrars, do: report(packet), else: packet

      packet =
        if packet.kind == :resolved and {from, to} not in s.keep,
          do: %{packet | kind: :mail},
          else: packet

      update(s, id, fn c ->
        queue = if side == :a, do: c.qa, else: c.qb
        # The peers must be able to finish their own name exchange while
        # a caller is in :global. Never pass a queued application packet.
        {_, from, to} = names(packet, s)
        system = not program?(from, s) and not program?(to, s)
        watcher = packet.kind == :monitor and packet.from in s.registrars

        if s.shared and packet.kind not in [:partition, :resolved] and queue == [] and
             (system or watcher) and
             not membership?(packet, s) do
          send_packet(other(c, side), bytes)
          c
        else
          if side == :a, do: %{c | qa: c.qa ++ [packet]}, else: %{c | qb: c.qb ++ [packet]}
        end
      end)
    else
      _ -> event({:closed, id}, s)
    end
  end

  defp event({:listener, node, pid}, s),
    do: %{s | listeners: Map.update(s.listeners, node, [pid], &[pid | &1])}

  defp event({:closed, id}, s) do
    for c <- s.conns, c.id == id, socket <- [c.sa, c.sb], socket, do: :gen_tcp.close(socket)
    %{s | conns: Enum.reject(s.conns, &(&1.id == id))}
  end

  defp event(_, s), do: s

  defp go_on(reader) do
    ref = Process.monitor(reader)
    send(reader, {:up, self(), ref})

    receive do
      {^ref, :ok} -> Process.demonitor(ref, [:flush]) && :ok
      {:DOWN, ^ref, _, _, _} -> :closed
    end
  end

  # the port on which a node listens (after each start of it)
  # and the number of this start of it, which every pid of the node has
  defp handle({:port, node, port, creation}, s) do
    {:ok,
     %{s | ports: Map.put(s.ports, node, port), creations: Map.put(s.creations, node, creation)}}
  end

  # Drop handshakes waiting for permission along with the live links.
  # None of their packets may reach the next peer under this name.
  defp handle({:down, node}, s) do
    s =
      for c <- s.conns, node in [c.a, c.b], reduce: s do
        acc -> event({:closed, c.id}, acc)
      end

    # The ports of this start of the node are of no use to the next one,
    # which is given new ones.
    for pid <- Map.get(s.listeners, node, []) do
      Process.unlink(pid)
      Process.exit(pid, :kill)
    end

    {:ok, %{s | ports: Map.delete(s.ports, node), listeners: Map.delete(s.listeners, node)}}
  end

  defp handle({:listeners, node}, s), do: {Map.get(s.listeners, node, []), s}

  # The reports of name servers that are kept here and mean something to
  # the server they are for, and the kills of a resolver of theirs.
  defp handle(:reports, s) do
    kept =
      for c <- s.conns,
          c.up,
          {from, to, queue} <- [{c.a, c.b, c.qa}, {c.b, c.a, c.qb}],
          packet <- queue,
          do: {from, to, packet}

    reports =
      for {from, to, %{kind: :partition} = p} <- kept,
          not reported?(p, to, s),
          do: {from, to, p.to}

    kills =
      for {from, _, p} <- kept,
          {:exit, :unknown, loser} <- [names(p, s)],
          loser != :unknown,
          kill?(p.bytes),
          do: {from, loser}

    {%{packets: Enum.sort(reports), kills: Enum.sort(kills)}, s}
  end

  defp handle({:registrars, pids}, s), do: {:ok, %{s | registrars: pids}}

  # the pairs {from, to} between which the last message of an exchange of
  # names (and what is behind it) is kept here, and lost with the connection
  defp handle({:keep, pairs}, s), do: {:ok, %{s | keep: pairs}}
  defp handle({:pids, pids, scopes}, s), do: {:ok, %{s | pids: pids, scopes: scopes}}
  defp handle({:lock_alias, tag, pid}, s), do: {:ok, put_in(s.refs[tag], {:lock, pid})}

  # the two may connect now (a connection that waits to be made is made)
  defp handle({:allow, pair}, s),
    do: {:ok, start_allowed(%{s | allow: [Enum.sort(pair) | s.allow]})}

  defp handle({:forbid, pair}, s), do: {:ok, %{s | allow: s.allow -- [Enum.sort(pair)]}}

  # passes what no process of the scenario can tell from its absence
  defp handle({:flush, flying}, s) do
    conns =
      for c <- s.conns do
        %{c | qa: pass(c, :a, c.qa, flying, s), qb: pass(c, :b, c.qb, flying, s)}
      end

    {:ok, %{s | conns: conns}}
  end

  # Lets the packet `want` arrive at the node `to`, and what is ahead of
  # it on the connection if that is nothing or in `early`; behind it a
  # message of the script to its own process there, to tell that the node
  # has taken it in.
  defp handle({:arrive, from, to, want, flying, early, barrier, time}, s) do
    until = :erlang.monotonic_time(:millisecond) + time
    arrive(from, to, want, flying, early, barrier, until, s)
  end

  defp handle({:pg, from, to, pid, flying, barrier}, s) do
    arrive(from, to, {:pg, pid}, flying, [], barrier, nil, s)
  end

  # whether such a packet is kept here
  defp handle({:queued?, from, to, want}, s) do
    found =
      for c <- s.conns,
          c.up,
          {^from, ^to, queue} <- [{c.a, c.b, c.qa}, {c.b, c.a, c.qb}],
          Enum.any?(queue, &same?(&1, want, s)),
          do: true

    {found != [], s}
  end

  defp handle({:await_reply, from, to, caller, time}, s) do
    until = :erlang.monotonic_time(:millisecond) + time
    arrive(from, to, {:lock_reply, :any, caller}, [], [], :pending, until, s)
  end

  defp arrive(from, to, want, flying, early, barrier, until, s) do
    found =
      for c <- s.conns,
          c.up,
          {side, ^from, ^to, queue} <- [{:a, c.a, c.b, c.qa}, {:b, c.b, c.a, c.qb}],
          at = Enum.find_index(queue, &same?(&1, want, s)),
          do: {c, side, queue, at}

    case List.last(found) do
      nil when is_nil(until) ->
        {:waiting, s}

      nil ->
        left = until - :erlang.monotonic_time(:millisecond)

        receive do
          {tag, _, _, _} = e when tag in [:hello, :packet, :accepted] ->
            again(e, from, to, want, flying, early, barrier, until, s)

          {:closed, _} = e ->
            again(e, from, to, want, flying, early, barrier, until, s)
        after
          max(left, 0) -> {{:error, "it is not on its way: #{inspect(show(s, from, to))}"}, s}
        end

      {_, _, _, _} when barrier == :pending ->
        {:pending, s}

      {c, side, queue, at} ->
        {ahead, [packet | rest]} = Enum.split(queue, at)

        case Enum.reject(
               ahead,
               &(silent?(&1, flying, s) or reported?(&1, to, s) or
                   Enum.any?(early, fn e -> same?(&1, e, s) end))
             ) do
          [] ->
            {n, agent, peer} = barrier

            # A join can be ahead of a message to another process on
            # this connection. Deliver both in order, but let the scope
            # process the update at its own step.
            for p <- ahead, membership?(p, s) do
              :ok = :peer.call(peer, GlaReplay.Agent, :ask, [{:pause_scope, p.to}])
            end

            socket = other(c, side)
            for p <- ahead, do: send_packet(socket, p.bytes)

            s = Enum.reduce([packet | ahead], s, &reported(&1, to, &2))

            case send_packet(socket, packet.bytes) do
              :ok ->
                unless n == :disconnect do
                  hello = [
                    <<112>>,
                    :erlang.term_to_binary({6, agent, :"", :gla_agent}),
                    :erlang.term_to_binary({:gla_barrier, n})
                  ]

                  send_packet(socket, IO.iodata_to_binary(hello))
                end

                s = update(s, c.id, &if(side == :a, do: %{&1 | qa: rest}, else: %{&1 | qb: rest}))

                {{:ok,
                  for(
                    p <- ahead,
                    not silent?(p, flying, s),
                    p.kind != :partition,
                    do: names(p, s)
                  )}, s}

              {:error, reason} ->
                {{:error, "send failed: #{inspect(reason)}"}, s}
            end

          [first | _] ->
            {{:error, "#{inspect(names(first, s))} is ahead of it on the connection"}, s}
        end
    end
  end

  defp again(e, from, to, want, flying, early, barrier, until, s),
    do: arrive(from, to, want, flying, early, barrier, until, event(e, s))

  defp pass(_c, _side, [], _flying, _s), do: []

  defp pass(c, side, [p | rest] = queue, flying, s) do
    to = if side == :a, do: c.b, else: c.a

    if c.up and (silent?(p, flying, s) or reported?(p, to, s)) and not membership?(p, s) do
      send_packet(other(c, side), p.bytes)
      pass(c, side, rest, flying, s)
    else
      queue
    end
  end

  defp send_packet(socket, bytes), do: :gen_tcp.send(socket, [<<byte_size(bytes)::32>>, bytes])

  defp show(s, from, to) do
    for c <- s.conns,
        {^from, ^to, queue} <- [{c.a, c.b, c.qa}, {c.b, c.a, c.qb}],
        p <- queue,
        do: names(p, s)
  end

  defp start_allowed(s) do
    conns =
      Enum.map(s.conns, fn c ->
        if c.sb == nil and Enum.sort([c.a, c.b]) in s.allow, do: connect(c, s), else: c
      end)

    %{s | conns: Enum.reject(conns, &(&1 == :gone))}
  end

  defp connect(c, s) do
    opts = [:binary, active: false, nodelay: true]

    case s.ports[c.b] && :gen_tcp.connect({127, 0, 0, 1}, s.ports[c.b], opts, 5000) do
      {:ok, sb} ->
        me = self()

        [a, _] =
          for {side, socket} <- [a: c.sa, b: sb],
              do: spawn_link(fn -> reader(me, c.id, side, socket) end)

        %{c | sb: sb, reader: a}

      _ ->
        :gen_tcp.close(c.sa)
        :gone
    end
  end

  # First the messages of the handshake (a length of two bytes), the last
  # of which is "r" of the node that connects and "a" of the other; then
  # packets (four bytes).
  defp reader(wire, id, side, socket) do
    with {:ok, <<n::16>>} when n in 1..@longest_frame <- :gen_tcp.recv(socket, 2),
         {:ok, <<kind, _::binary>> = frame} <- :gen_tcp.recv(socket, n) do
      send(wire, {:hello, id, side, frame})

      case {side, kind} do
        {:a, ?r} -> accepted(wire, id, side, socket)
        {:b, ?a} -> packets(wire, id, side, socket)
        _ -> reader(wire, id, side, socket)
      end
    else
      _ -> send(wire, {:closed, id})
    end
  end

  # (a node sends nothing before the other one has accepted)
  defp accepted(wire, id, side, socket) do
    receive do
      {:up, from, ref} ->
        send(from, {ref, :ok})
        packets(wire, id, side, socket)
    after
      0 ->
        case :gen_tcp.recv(socket, 1, 10) do
          {:error, :timeout} -> accepted(wire, id, side, socket)
          _ -> send(wire, {:closed, id})
        end
    end
  end

  defp packets(wire, id, side, socket) do
    with {:ok, <<n::32>>} when n <= @longest_packet <- :gen_tcp.recv(socket, 4),
         {:ok, bytes} <- bytes(socket, n, []) do
      send(wire, {:packet, id, side, bytes})
      packets(wire, id, side, socket)
    else
      _ -> send(wire, {:closed, id})
    end
  end

  @chunk 0x1000000
  defp bytes(_socket, 0, acc), do: {:ok, IO.iodata_to_binary(acc)}

  defp bytes(socket, n, acc) do
    with {:ok, part} <- :gen_tcp.recv(socket, min(n, @chunk)),
         do: bytes(socket, n - byte_size(part), [acc | part])
  end

  defp plain(<<"N", flags::64, rest::binary>>),
    do: <<"N", flags &&& bnot(@hidden)::64, rest::binary>>

  defp plain(frame), do: frame

  defp update(s, id, f),
    do: %{s | conns: Enum.map(s.conns, &if(&1.id == id, do: f.(&1), else: &1))}

  defp other(c, :a), do: c.sb
  defp other(c, :b), do: c.sa

  # What a packet is (the distribution protocol's control messages).
  defp read(<<112, rest::binary>> = bytes) do
    {control, _} = :erlang.binary_to_term(rest, [:used])
    {kind, from, to, ref} = control(control)
    {:ok, %{bytes: bytes, kind: kind, from: from, to: to, ref: ref, stale: false}}
  rescue
    _ -> :error
  end

  defp read(_), do: :error

  # A message to a process of an earlier start of the node: the node
  # that gets it has no such process and drops it. (A pid has the number
  # of the start of its node, the creation, in its last four bytes as an
  # external term.)
  defp stale?(%{kind: :mail, to: pid}, creation) when is_pid(pid) and is_integer(creation) do
    binary = :erlang.term_to_binary(pid)
    <<of_pid::32>> = binary_part(binary, byte_size(binary) - 4, 4)
    of_pid != creation
  end

  defp stale?(_, _), do: false

  defp control({29, _, from, _, _, _}), do: {:erpc, from, nil, nil}
  defp control({2, _, to}), do: {:mail, nil, to, nil}
  defp control({22, from, to}), do: {:mail, from, to, nil}
  defp control({6, from, _, to}), do: {:mail, from, {:name, to}, nil}
  defp control({33, from, ref}), do: {:mail, from, {:alias, ref}, nil}
  defp control({19, from, to, ref}) when is_atom(to), do: {:monitor, from, {:name, to}, ref}
  defp control({19, from, to, ref}), do: {:monitor, from, to, ref}
  defp control({21, from, to, _, _}), do: {:down, from, to, nil}
  defp control({28, from, to, _}), do: {:down, from, to, nil}
  defp control({1, from, to}), do: {:linkreq, from, to, nil}
  defp control({35, _, from, to}), do: {:unlinkreq, from, to, nil}
  defp control({3, from, to, _}), do: {:farexit, from, to, nil}
  defp control({24, from, to}), do: {:farexit, from, to, nil}
  defp control({8, from, to, _}), do: {:exit, from, to, nil}
  defp control({26, from, to}), do: {:exit, from, to, nil}
  defp control(other), do: {:other, elem(other, 0), nil, nil}

  defp report(%{kind: :mail, to: {:name, :global_name_server}, bytes: <<112, rest::binary>>} = p) do
    {_, used} = :erlang.binary_to_term(rest, [:used])

    case :erlang.binary_to_term(binary_part(rest, used, byte_size(rest) - used), [:safe]) do
      {:lost_connection, a, creation, op, b} ->
        %{p | kind: :partition, to: {:lost_connection, a, b}, ref: {:report, creation, op}}

      {:remove_connection, a} ->
        %{p | kind: :partition, to: {:remove_connection, a}}

      {:"$gen_cast", cast} when elem(cast, 0) == :resolved ->
        %{p | kind: :resolved}

      _ ->
        p
    end
  rescue
    ArgumentError -> p
  end

  defp report(p), do: p

  # A name server passes a report on to the others, so one can come to a
  # node twice. The second changes nothing (global.erl,
  # get_lost_connection_info), and the trace has none.
  defp reported(%{ref: {:report, creation, op}, to: {_, a, b}}, to, s),
    do: put_in(s.reported[{to, a, b}], {creation, op})

  defp reported(_, _, s), do: s

  defp reported?(%{ref: {:report, creation, op}, to: {_, a, b}}, to, s) do
    case s.reported[{to, a, b}] do
      {^creation, had} -> op <= had
      _ -> false
    end
  end

  defp reported?(_, _, _), do: false

  defp names(%{to: {:alias, ref}} = p, s) do
    case s.refs[ref] do
      {:lock, pid} -> {:lock_reply, name(p.from, s), name(pid, s)}
      pid -> {p.kind, name(p.from, s), name(pid, s)}
    end
  end

  defp names(p, s), do: {p.kind, name(p.from, s), name(p.to, s)}
  defp name({:name, _} = to, _s), do: to
  defp name(nil, _s), do: :unknown
  defp name(pid, s), do: Map.get(s.pids, pid, :unknown)

  # Discovery is addressed to the scope name. Its reply and subsequent
  # updates go to a pid. Let the empty handshake through in both OTP
  # protocols so the peer can publish its first join.
  defp membership?(%{kind: :mail, to: pid, bytes: <<112, rest::binary>>}, s)
       when is_pid(pid) do
    if pid in s.scopes do
      {_, used} = :erlang.binary_to_term(rest, [:used])

      case :erlang.binary_to_term(binary_part(rest, used, byte_size(rest) - used), [:safe]) do
        {:discover, _} -> false
        {:discover, _, _} -> false
        {:"$gen_cast", {:sync, _, []}} -> false
        {:"$gen_cast", {:local_data, _, _, data}} when data == %{} -> false
        _ -> true
      end
    else
      false
    end
  rescue
    # (not a term, or one with an atom this script has never had: no
    # part of the handshake of two scopes, which is what is let through)
    _ -> true
  end

  defp membership?(_, _), do: false

  # The model attributes the default resolver's kill to the winning
  # owner. OTP runs the resolver in a separate process on that node.
  # (The kill is made by a process that global starts there and that is
  # gone by now: what is left of it is the node in its pid.)
  defp same?(p, {:gnexit, winner, loser}, s) do
    names(p, s) == {:exit, :unknown, loser} and kill?(p.bytes) and is_pid(p.from) and
      Enum.any?(s.pids, fn {pid, name} -> name == winner and node(pid) == node(p.from) end)
  end

  defp same?(p, {:partition, report}, _s), do: p.kind == :partition and p.to == report
  defp same?(p, {:pg, pid}, s), do: p.to == pid and membership?(p, s)

  # (a DOWN names what was watched, which can be a name)
  defp same?(p, {kind, from, to}, s) do
    {k, f, t} = names(p, s)

    k == kind and (k != :mail or (p.to not in s.scopes and p.from not in s.scopes)) and
      (f == from or f == :unknown or (k == :down and not is_pid(p.from)) or from == :any) and
      (t == to or t == :unknown)
  end

  defp kill?(<<112, rest::binary>>) do
    case :erlang.binary_to_term(rest, [:used]) do
      {{8, _, _, :kill}, _} ->
        true

      {{26, _, _}, used} ->
        :erlang.binary_to_term(binary_part(rest, used, byte_size(rest) - used), [:safe]) == :kill

      _ ->
        false
    end
  end

  # Between processes that are not the scenario's; or a signal that the
  # model has no entry for, because nobody can tell whether it has arrived:
  # a monitor of a process that is there, the end of a monitor, an
  # acknowledgement, an exit signal or DOWN that nobody waits for any more.
  defp silent?(%{kind: kind}, _, _) when kind in [:partition, :resolved], do: false

  defp silent?(p, flying, s) do
    {kind, from, to} = names(p, s)

    cond do
      kind == :other -> true
      from == :unknown and to == :unknown -> true
      # (the model has a message to a process of an earlier start of a
      # node as dropped; if a trace has it arrive, it is kept for that)
      p.stale and not Enum.any?(flying, &same?(p, &1, s)) -> true
      kind in [:mail, :lock_reply] -> not program?(from, s) and not program?(to, s)
      true -> not Enum.any?(flying, &same?(p, &1, s))
    end
  end

  defp program?(:unknown, _s), do: false
  defp program?({:name, _}, _s), do: false
  defp program?(_, _s), do: true
end

defmodule GlaReplay.Main do
  @compile [:no_bool_opt, :no_ssa_opt]

  # Starts the nodes, takes the steps of the trace one after the other and
  # compares what the nodes do with what each step says.
  alias GlaReplay.{Agent, Instrument, Wire}

  @time 10_000

  def run(c) do
    Process.flag(:trap_exit, true)
    dir = Path.join(System.tmp_dir!(), "gla_replay_" <> c.id)
    # (for the first lines of the script, which end it when it is killed)
    :persistent_term.put(:gla_dir, dir)
    limit(c.limit, dir)

    status =
      try do
        File.mkdir!(dir)
        File.chmod!(dir, 0o700)
        replay(c, dir)
      catch
        {:cannot, n, text} ->
          IO.puts("COULD NOT REPLAY: step #{n}: #{text}")
          3

        kind, reason ->
          # (an error of the script, with where it was: the verdict is
          # the last line all the same)
          IO.puts(Exception.format(kind, reason, __STACKTRACE__))
          line = kind |> Exception.format_banner(reason) |> String.split("\n") |> hd()
          at = if n = Process.get(:gla_step), do: "step #{n}: ", else: ""
          IO.puts("COULD NOT REPLAY: #{at}the script itself failed: #{line}")
          3
      after
        for peer <- Process.get(:gla_peers, []), do: stop_peer(peer)
        File.rm_rf(dir)
      end

    System.halt(status)
  catch
    # (nobody reads the output any more)
    _, _ -> System.halt(3)
  end

  # (a node ends when this process of the operating system ends: it reads
  # its standard input)
  defp limit(ms, dir) do
    spawn(fn ->
      Process.sleep(ms)

      try do
        IO.puts("COULD NOT REPLAY: not done after #{div(ms, 1000)} s")
        File.rm_rf(dir)
      after
        System.halt(3)
      end
    end)
  end

  defp replay(c, dir) do
    s = start_nodes(c, dir)
    s = start_processes(c, s)
    s = Enum.reduce(c.steps, s, &step/2)
    verdict(c, s)
  end

  # ---- the nodes

  defp start_nodes(c, dir) do
    nodes = Keyword.keys(c.nodes)
    # (the one node of a scenario without nodes: is nonode@nohost)
    real = Map.new(nodes, &{&1, String.replace("#{&1}", "@", "-") <> "-#{c.id}"})
    Wire.start(c.shared)

    beams = instrumented(c)

    for {mod, code} <- c.runtime,
        mod == GlaReplay.Epmd,
        do: File.write!(Path.join(dir, "#{mod}.beam"), code)

    s = %{
      c: c,
      dir: dir,
      real: real,
      short: Map.new(real, fn {n, r} -> {:"#{r}@127.0.0.1", n} end),
      beams: beams,
      peers: %{},
      agents: %{},
      starts: 0,
      restart: c.restart,
      gone: %{},
      pids: %{},
      names: %{},
      where: %{},
      at: %{},
      timers: %{},
      due: [],
      ended: %{},
      left_out: 0,
      blind: [],
      gn_seen: nil,
      gn_calls: %{},
      gn_answers: %{},
      gn_exchange: nil,
      gn_told: [],
      gn_unlocking: [],
      gn_resolver: nil,
      callback: %{},
      states: %{},
      results: %{},
      scopes: [],
      early_locks: %{},
      completed: %{},
      barrier: 0,
      step: 0,
      begun: Map.new(c.started, &{&1, true}),
      held: %{},
      kept: 0,
      moved: []
    }

    s = start_peers(nodes, s)

    if c.shared do
      registrars = for node <- nodes, do: call(s, node, Process, :whereis, [:global_name_server])
      :ok = Wire.ask({:registrars, registrars})
    end

    for [a, b] <- c.links do
      :ok = Wire.ask({:allow, [a, b]})
      true = call(s, a, Node, :connect, [long(s, b)])
      :ok = Wire.ask({:forbid, [a, b]})
    end

    links(s, c.links)

    if c.shared do
      for node <- nodes, do: :ok = call(s, node, :global, :sync, [])
      until = :erlang.monotonic_time(:millisecond) + 3 * @time
      for node <- nodes, do: hold_name_server(s, node, until)
    end

    s
  end

  defp hold_name_server(s, node, until) do
    others = for {other, _} <- s.real, other != node, do: long(s, other)
    held = for {^node, other} <- s.c.late, do: long(s, other)

    cond do
      ask(s, node, {:hold_name_server, others, held}) ->
        :ok

      :erlang.monotonic_time(:millisecond) > until ->
        raise "the name server of #{node} does not come to rest after the nodes have connected"

      true ->
        Process.sleep(10) && hold_name_server(s, node, until)
    end
  end

  # Only the VM boots overlap. The controller owns every peer from
  # launch, even if a different one fails to start. Set up each in order
  # before allowing the first connection through the wire.
  defp start_peers(nodes, s) do
    boots =
      for {node, creation} <- Enum.with_index(nodes, s.starts + 4), do: boot(node, creation, s)

    Enum.reduce(boots, s, &start_node/2)
  end

  defp boot(node, creation, s) do
    ports =
      for {other, name} <- s.real,
          other != node,
          arg <- [~c"-gla_ports", to_charlist(name), ~c"#{Wire.listen(node, other)}"],
          do: arg

    never = if s.c.auto_connect, do: [], else: [~c"-kernel", ~c"dist_auto_connect", ~c"never"]

    # The emulator rounds creations below 4 up to 4. Reusing one can
    # make a pid of the previous peer refer to a new process.
    args =
      [~c"+S", ~c"1:1", ~c"+sbwt", ~c"none", ~c"-pa", to_charlist(s.dir)] ++
        Enum.flat_map(s.c.paths, &[~c"-pa", to_charlist(Path.expand(&1))]) ++
        [~c"-kernel", ~c"inet_dist_use_interface", ~c"{127,0,0,1}", ~c"-start_epmd", ~c"false"] ++
        [~c"-epmd_module", ~c"Elixir.GlaReplay.Epmd", ~c"-gla_creation", ~c"#{creation}"] ++
        [
          ~c"-connect_all",
          to_charlist(s.c.shared),
          ~c"-kernel",
          ~c"prevent_overlapping_partitions",
          to_charlist(s.c.connect_all)
        ] ++
        [~c"-kernel", ~c"logger_level", ~c"critical"] ++
        [~c"-kernel", ~c"net_ticktime", ~c"3600", ~c"-kernel", ~c"net_setuptime", ~c"100"] ++
        ports

    ref = make_ref()
    until = :erlang.monotonic_time(:millisecond) + 60_000

    {:ok, peer, _} =
      :peer.start_link(%{
        name: String.to_charlist(s.real[node]),
        host: ~c"127.0.0.1",
        longnames: true,
        connection: :standard_io,
        wait_boot: {self(), ref},
        args: args ++ never
      })

    Process.put(:gla_peers, [peer | Process.get(:gla_peers, [])])
    {node, peer, creation, ref, until}
  end

  defp start_node({node, peer, creation, ref, until}, s) do
    name = long(s, node)

    receive do
      {^ref, {:started, ^name, ^peer}} -> :ok
      {^ref, {:boot_failed, reason, ^peer}} -> exit({:boot_failed, reason})
      {:EXIT, ^peer, reason} -> exit(reason)
    after
      max(0, until - :erlang.monotonic_time(:millisecond)) -> exit(:timeout)
    end

    s = put_in(s.peers[node], peer)
    secret(s, node)
    {:ok, _} = call(s, node, :application, :ensure_all_started, [:elixir])

    # (only `gen` is a module of OTP's own)
    if List.keymember?(s.beams, :gen, 0), do: call(s, node, :code, :unstick_mod, [:gen])

    for {mod, code} <- s.c.runtime ++ s.beams,
        do: {:module, ^mod} = call(s, node, :code, :load_binary, [mod, ~c"replay", code])

    agent = call(s, node, Agent, :start, [])
    port = call(s, node, :persistent_term, :get, [:gla_dist_port])
    :ok = Wire.ask({:port, node, port, creation})
    %{s | agents: Map.put(s.agents, node, agent), starts: s.starts + 1}
  end

  # The cookie goes over the standard input of the node and not into its
  # arguments, which every user of the machine can read. (No connection to
  # the node is let through before its port is known, below.)
  defp secret(s, node) do
    # If the peer dies after reporting its boot, the exit from peer.call
    # includes all the arguments of set_cookie.
    try do
      true = call(s, node, :erlang, :set_cookie, [String.to_atom(s.c.cookie)])
    catch
      _, _ -> raise "could not set the cookie of node #{node}"
    end

    arguments =
      inspect(call(s, node, :init, :get_arguments, []),
        limit: :infinity,
        printable_limit: :infinity
      )

    if arguments =~ "cookie" or arguments =~ s.c.cookie,
      do: raise("the arguments of the node #{node} tell its cookie")

    if call(s, node, :erlang, :get_cookie, []) != String.to_atom(s.c.cookie),
      do: raise("the node #{node} does not have the cookie of this script")
  end

  defp stop_peer(peer) do
    :peer.stop(peer)
  catch
    _, _ -> :ok
  end

  defp call(s, node, m, f, args, time \\ 60_000), do: :peer.call(s.peers[node], m, f, args, time)
  defp ask(s, node, request), do: call(s, node, Agent, :ask, [request])
  defp long(s, node), do: :"#{s.real[node]}@127.0.0.1"

  # The modules of the scenario with the stops in them, as Erlang code.
  defp instrumented(c) do
    for {mod, beam} <- c.laws do
      with {:error, reason} <- :code.load_binary(mod, ~c"replay", beam),
           do:
             raise("#{inspect(mod)} of this script: #{reason} (it is for OTP #{c.otp} or later)")
    end

    files = for file <- c.files, {mod, beam} <- Code.compile_file(file), do: {mod, beam}

    named =
      for mod <- c.modules, not List.keymember?(files, mod, 0) do
        case c.laws[mod] || :code.get_object_code(mod) do
          {^mod, beam, _} -> {mod, beam}
          beam when is_binary(beam) -> {mod, beam}
          :error -> raise "the module #{inspect(mod)} of the scenario was not found"
        end
      end

    modules = files ++ named

    for {{_, _, arity}, {mod, fun}} <- c.stubs do
      unless Keyword.has_key?(modules, mod) and Code.ensure_loaded?(mod) and
               function_exported?(mod, fun, arity),
             do:
               raise("stub #{inspect(mod)}.#{fun}/#{arity} must be exported by a scenario module")
    end

    if map_size(c.stubs) > 0,
      do: IO.puts("Replaying with clock and timer stubs: #{inspect(c.stubs)}")

    # A stub replaces a call where the model replaces it: in the modules
    # of the scenario, and in the supervisor code, which the model runs
    # from OTP's source like the scenario's own. :erpc, gen_server's
    # multi_call and :global are parts of the model itself there, with no
    # call of a clock or a timer: their copies here keep the real ones
    # (the time of a call, of a lock request).
    gates = Map.merge(c.gates, c.stubs)

    {extra, gates} =
      if c.supervisor do
        redirects =
          Map.merge(
            Instrument.starts(Supervisor, GlaReplay.Supervisor),
            Instrument.starts(:supervisor, :gla_supervisor)
          )

        {Instrument.supervisors(gates), Map.merge(gates, redirects)}
      else
        {[], gates}
      end

    {extra, gates} =
      Enum.reduce(Instrument.protocols(c.steps, c.gates), {extra, gates}, fn
        {beam, redirects}, {extra, gates} -> {[beam | extra], Map.merge(gates, redirects)}
      end)

    {extra, gates} =
      Enum.reduce(Instrument.wrappers(modules, gates), {extra, gates}, fn
        {beam, redirects}, {extra, gates} -> {[beam | extra], Map.merge(gates, redirects)}
      end)

    {global, redirects} = Instrument.global(c.steps)
    gates = Map.merge(gates, redirects)
    gen = if c.shared, do: [Instrument.gen()], else: []

    gen ++
      extra ++
      global ++ for {mod, beam} <- modules, do: {mod, Instrument.module(mod, beam, gates)}
  end

  # ---- the processes

  # (each is stopped before its first call)
  defp start_processes(c, s) do
    home = for {node, names} <- c.nodes, name <- names, into: %{}, do: {name, node}
    later = for {_, clients} <- c.restart, {name, _} <- clients, do: name
    clients = Keyword.drop(c.clients, later)
    s = Enum.reduce(clients, s, fn {name, mfa}, s -> {name, mfa, home[name]} |> declare(s) end)

    s =
      Enum.reduce(c.servers, s, fn {name, {m, f, args}}, s ->
        case ask(s, home[name], {:server, m, f, args(args, s)}) do
          pid when is_pid(pid) -> known(s, name, home[name], pid)
          other -> raise "#{name} did not start: #{inspect(other)}"
        end
      end)

    for {node, _} <- c.nodes, do: true = ask(s, node, {:given, s.pids})

    for name <- c.registered -- later,
        do: true = ask(s, home[name], {:register, s.pids[name], name})

    run_clients(clients, s)
  end

  defp run_clients(clients, s) do
    Enum.reduce(clients, s, fn {name, {m, f, args}}, s ->
      ask(s, s.where[name], {:run, s.pids[name], m, f, args(args, s)})
      s
    end)
  end

  defp declare({name, _mfa, node}, s),
    do: known(s, name, node, ask(s, node, {:client, name in s.c.keep_alive}))

  defp known(s, name, node, pid) do
    s = %{
      s
      | pids: Map.put(s.pids, name, pid),
        names: Map.put(s.names, pid, name),
        where: Map.put(s.where, name, node)
    }

    :ok = Wire.ask({:pids, Map.drop(s.names, s.scopes), s.scopes})
    s
  end

  # what the scenario gives its processes: {:pid, name} is that process, and
  # the name of a node of the scenario is the name that the node has here
  defp args(term, s) do
    case term do
      node when is_map_key(s.real, node) -> long(s, node)
      {:pid, name} when is_map_key(s.pids, name) -> s.pids[name]
      t when is_tuple(t) -> t |> Tuple.to_list() |> args(s) |> List.to_tuple()
      [h | t] -> [args(h, s) | args(t, s)]
      %{} = m -> Map.new(:maps.to_list(m), fn {k, v} -> {args(k, s), args(v, s)} end)
      other -> other
    end
  end

  # ---- the steps

  defp step(step, s) do
    s = %{s | step: step.n}
    Process.put(:gla_step, step.n)
    later = if step[:moved], do: "   (taken here, and not in its place in the trace)", else: ""
    IO.puts("#{String.pad_leading(to_string(step.n), 3)} [#{step.proc}] #{step.text}#{later}")
    s = if step[:moved], do: %{s | moved: [step.n | s.moved]}, else: s

    # A connection ends in this step. The scopes that have members of
    # the other node are told at once; each handles that at a step of its
    # own, and waits until then.
    for p <- Map.get(step, :pause, []),
        is_map_key(s.pids, p) and is_map_key(s.peers, s.where[p]) do
      :ok = ask(s, s.where[p], {:pause_scope, s.pids[p]})
    end

    # (the end of a connection that the model's name server has nothing to
    # do about: the real one gets it all the same)
    for {node, class} <- Map.get(step, :quiet, []),
        do: ask(s, node, {:gn_pass, args(class, s)})

    s = blind(step, s)
    prerequisites(step, s)
    taken = take(step, s)

    # A timer step has just checked the message on the node, including
    # its actual reference. Keep the payload for the later mailbox read.
    done =
      case step do
        %{do: :timer, timer: id, proc: p} -> {:timer, p, s.timers[id].message}
        _ -> step.do
      end

    s = put_in(taken.completed[step.n], done)
    s = breaks(step, s)
    s = Enum.reduce(step.died, s, &died/2)
    s = timers(step, s)
    if step.links, do: links(s, step.links)
    :ok = Wire.ask({:flush, step.flying})
    if Map.has_key?(step, :gn), do: name_servers(step, s, soon()), else: s
  end

  # The connection of an exchange of names has ended in this step. From
  # here on the two nodes' processes that hold the lock run: each gives it
  # back when its server tells it to, and is stopped then (name_servers/3).
  defp breaks(%{breaks: sites}, s) do
    if s.gn_exchange != :ready, do: cannot(s, "no exchange of names has come so far")
    :ok = Wire.ask({:keep, []})
    for site <- sites, do: :ok = ask(s, site, {:locker, :go})
    %{s | gn_exchange: nil, gn_told: [], gn_unlocking: sites}
  end

  defp breaks(_, s), do: s

  # A stop of a process on a node that is not connected, with no
  # automatic connection: OTP has taken the messages of its monitors
  # before the script could look at the mailbox (Gate.effect/5, "stop").
  # The step is not told to have shown them.
  defp blind(%{do: :turn, proc: p, box: box, n: n}, s) when box != nil do
    case s.at[p] do
      {:stop_down, _, _} ->
        IO.puts(
          "    (only the exit reason of #{p} was observed, :nodedown: not the DOWN messages of the stop, which the trace has here)"
        )

        %{s | blind: s.blind ++ [n]}

      _ ->
        s
    end
  end

  defp blind(_, s), do: s

  # The previous step has already compared these tables and packets
  # with the nodes. An acknowledgement and a resolver decision neither
  # install nor remove names: a missing write cannot be made up here.
  defp prerequisites(_, %{gn_seen: nil}), do: :ok

  defp prerequisites(%{do: op, gn: gn}, s) when op in [:gn_written, :gn_decide, :gn_resolve] do
    for {site, server} <- s.gn_seen.servers, server.names != gn.servers[site].names do
      cannot(
        s,
        "the name server of #{site} has the names #{short(server.names)}. " <>
          "The trace is missing a change of names before this step"
      )
    end
  end

  # A connection alone changes no server's list. A nodedown is
  # handled by one server; any report it sends has a step of its own.
  defp prerequisites(%{do: :connect, gn: gn}, s), do: same_lists(s, gn, nil)

  defp prerequisites(%{do: :gn_let, class: {:nodedown, _}, gn: gn, site: site}, s),
    do: same_lists(s, gn, site)

  defp prerequisites(%{do: :gn_let, class: {:write, _, _}, proc: p}, s) do
    if s.gn_calls[p] != :begun, do: cannot(s, "#{p} has not asked for a change of names")
  end

  defp prerequisites(%{do: :partition, report: report, over: {a, b}} = step, s) do
    # A signal kept across the cut arrives later in the model, so
    # it must still be in the trace's list of signals in flight.
    if step[:kept] && step.kept.want not in step.flying,
      do:
        cannot(
          s,
          "the signal #{inspect(step.kept.want)} cannot arrive: it is not on its way in the trace"
        )

    unless {a, b, report} in s.gn_seen.packets,
      do:
        cannot(
          s,
          "the signal #{inspect(report)} cannot arrive: it was not on its way from #{a} to #{b}"
        )

    # Disconnecting a and b cannot consume a report held on another
    # connection. The controller must have delivered it in a prior step.
    if step.links != nil do
      for {from, to, packet} <- s.gn_seen.packets -- step.gn.packets,
          Enum.sort([from, to]) in step.links do
        cannot(
          s,
          "#{inspect(packet)} of the name server of #{from} is on its way to #{to}, " <>
            "and the trace has no such report on this unchanged connection"
        )
      end
    end
  end

  defp prerequisites(_, _), do: :ok

  defp same_lists(s, gn, except) do
    for {site, server} <- s.gn_seen.servers,
        site != except,
        server.known != gn.servers[site].known do
      cannot(
        s,
        "the name server of #{site} lists the nodes #{short(server.known)}. " <>
          "This step cannot change that list"
      )
    end
  end

  # Time passes, in the trace. On the nodes nothing is to be seen of that
  # but the timers that fire (the next step but this one).
  defp take(%{do: :tick, due: due}, s) do
    for id <- due, do: started(s, id)
    %{s | due: due}
  end

  # The timer fires: the real one has not until now (timers/2, after the
  # step before), and does so while this step waits.
  defp take(%{do: :timer, proc: p, timer: id} = step, s) do
    timer = started(s, id)
    if timer.proc != p, do: cannot(s, "the timer of step #{id} is not one of #{p}")

    if step.due and id not in s.due,
      do: cannot(s, "the timer of step #{id} fires, and its time has not passed in the trace")

    await_timer(s, id, timer, :erlang.monotonic_time(:millisecond) + timer.ms + 3000)
    :ok = ask(s, s.where[p], {:timer_over, s.pids[p]})
    %{s | timers: Map.delete(s.timers, id), due: List.delete(s.due, id)}
  end

  # ---- the name servers of :global
  #
  # Each is held in front of a message that the trace has a step for
  # (GlaReplay.Gate.name_server/3).

  # a name server handles the message that the step is about
  defp take(%{do: :gn_let, site: site, class: {:nodedown, node} = class, late: true}, s) do
    unless ask(s, site, {:give_nodedown, long(s, node)}),
      do: cannot(s, "#{site} has no end of the connection to #{node} that was kept back")

    let(s, site, class)
  end

  defp take(%{do: :gn_let, site: site, class: class}, s), do: let(s, site, class)

  # The registrar has the answers of all nodes: so has the caller. (It is
  # suspended, and does not look.)
  defp take(%{do: :gn_written, by: p}, s) do
    if s.gn_calls[p] != :begun, do: cannot(s, "#{p} has not asked for a change of names")
    answered(s, p, soon())
    put_in(s.gn_calls[p], :answered)
  end

  defp take(%{do: :gn_waits, proc: p}, s) do
    if s.gn_calls[p] == nil, do: cannot(s, "#{p} has not asked for a change of names")
    s
  end

  # the caller goes on with the answer
  defp take(%{do: :gn_done, proc: p} = step, s) do
    case s.gn_calls[p] do
      :answered ->
        :ok

      other ->
        cannot(s, "#{p} goes on with a change of names that is not done (#{inspect(other)})")
    end

    expected = s.gn_answers[p]

    case go(step |> Map.merge(%{born: []}), p, nil, s) do
      {{:stop, {:global, answer}}, s} ->
        same(s, "#{p}, :global returned", expected, answer)
        s = %{s | gn_calls: Map.delete(s.gn_calls, p)}
        put_in(s.at[p], :after)

      {other, s} ->
        cannot(s, "#{p} did not come back from :global: #{inspect(other)}")
    end
  end

  # The two nodes of a new connection exchange their names. OTP starts
  # that at a moment of its own: the script has kept the process that does
  # it suspended until now. When the resolvers of both nodes have decided,
  # the two servers are held in front of that.
  defp take(%{do: :gn_decide, kill: {from, loser}} = step, s) do
    s = exchange(step, s)
    # (`at_once`: the resolver has killed a process of its own node)
    if step.at_once, do: dead(loser, soon(), s), else: await_kill(s, args(from, s), loser, soon())
    for site <- step.tell, do: ended(s, site, loser, step.flying, soon())
    decided(step.sites, s)
    %{s | gn_exchange: :decided}
  end

  defp take(%{do: :gn_resolve, proc: p, site: site, args: expected} = step, s) do
    s = exchange(step, s)
    [name, remote, local] = args(expected, s)

    # global:exchange_names/4 calls resolve_it on node(LocalPid).
    if is_pid(local) and node(local) != long(s, site),
      do:
        cannot(
          s,
          "no matching :global name resolver on #{site}: the local owner is on another node"
        )

    case ask(s, site, {:worker, {:resolver, name, remote, local}, @time}) do
      pid when is_pid(pid) -> known(%{s | gn_resolver: p}, p, site, pid)
      _ -> cannot(s, "no matching :global name resolver on #{site}")
    end
  end

  defp take(%{do: :gn_resolved, proc: p} = step, s) do
    if s.gn_resolver != p, do: cannot(s, "#{p} is not the resolver of a name")
    dead(p, soon(), s)
    decided(step.sites, s)
    %{s | gn_resolver: nil, gn_exchange: :decided}
  end

  defp take(%{do: :gn_ready} = step, s) do
    s =
      if step.begins do
        s = exchange(step, s)
        decided(step.sites, s)
        s
      else
        if s.gn_exchange != :decided, do: cannot(s, "no conflict of names has been decided")
        s
      end

    for {site, class} <- step.ready, do: held_at(s, site, args(class, s), soon())
    # (they have the lock, and wait for their servers to be done)
    for site <- step.sites, do: :ok = ask(s, site, {:locker, :stop})
    %{s | gn_exchange: :ready, gn_told: []}
  end

  defp take(%{do: :gn_apply, site: site} = step, s) do
    if s.gn_exchange != :ready, do: cannot(s, "no exchange of names has come so far")
    # A third node is told the names by the locker of the node that lists
    # it, which deletes its lock right behind that.
    told = step.told_by -- s.gn_told
    for a <- told, do: :ok = ask(s, a, {:locker, :go})
    s = %{s | gn_told: s.gn_told ++ told}

    s = Enum.reduce(step.first, s, &let(&2, site, &1))
    let(s, site, :apply)
  end

  # The server applies the names of an exchange whose connection has ended:
  # it has been held in front of them since before that.
  defp take(%{do: :gn_late, site: site}, s) do
    held_at(s, site, :apply, soon())
    let(s, site, :apply)
  end

  # The lockers delete their lock on all nodes. The script has kept them
  # from it until now (but those that had to tell a third node).
  defp take(%{do: :gn_unlock} = step, s) do
    if s.gn_exchange != :ready, do: cannot(s, "no exchange of names has come so far")

    for a <- step.edge -- s.gn_told do
      unless ask(s, a, :name_server).locked,
        do: cannot(s, "the name server of #{a} has no lock of the exchange of names")

      :ok = ask(s, a, {:locker, :go})
    end

    for a <- step.sites, do: unlocked(s, a, soon())
    for a <- step.edge, do: done(s, a, soon())
    %{s | gn_exchange: nil, gn_told: []}
  end

  defp take(%{do: :left_out}, s), do: %{s | left_out: s.left_out + 1}

  defp take(%{do: :nothing}, s), do: s

  defp take(%{do: :local_lock, proc: p}, s) do
    case ask(s, s.where[p], {:local_lock, s.pids[p]}) do
      :ok -> s
      :missing -> cannot(s, "#{p} has no pending local lock request")
    end
  end

  defp take(%{do: :pg_sync} = step, s) do
    await_pg(step, s, :erlang.monotonic_time(:millisecond) + @time)
  end

  # Keep old pids for messages to a previous incarnation. Its agent
  # cannot answer for them once the peer has stopped.
  defp take(%{do: :node_down, node: node}, s) do
    gone =
      for {name, ^node} <- s.where, not is_map_key(s.gone, name), into: s.gone do
        case ask(s, node, {:info, s.pids[name]}) do
          {:alive, _} -> {name, {:dead, :"$nodedown"}}
          {:dead, _} = dead -> {name, dead}
        end
      end

    :ok = :peer.stop(s.peers[node])
    :ok = Wire.ask({:down, node})

    %{
      s
      | peers: Map.delete(s.peers, node),
        agents: Map.delete(s.agents, node),
        gone: gone,
        at: Map.drop(s.at, Map.keys(gone))
    }
  end

  defp take(%{do: :node_up, node: node}, s) do
    {clients, rest} = Keyword.pop_first(s.restart, node)
    s = start_peers([node], %{s | restart: rest})
    s = Enum.reduce(clients, s, fn {name, mfa}, s -> declare({name, mfa, node}, s) end)
    true = ask(s, node, {:given, s.pids})

    # (as at the start of the script: `registered:` of the scenario)
    for {name, _} <- clients,
        name in s.c.registered,
        do: true = ask(s, node, {:register, s.pids[name], name})

    run_clients(clients, s)
  end

  # A message that the script has kept arrives.
  defp take(%{do: :release, sent: n, proc: p} = step, s) do
    case Map.pop(s.held, n) do
      {nil, _} ->
        cannot(s, "the message of step #{n} cannot arrive: the script has none of that step")

      {at, held} ->
        case ask(s, s.where[p], {:release, at}) do
          :ok ->
            %{s | held: held}

          :behind ->
            cannot(
              s,
              "the message of step #{n} cannot arrive: its sender has sent #{step.proc} another one before, which has not arrived. The BEAM keeps the order of the signals of one process to another"
            )

          :missing ->
            cannot(s, "the message of step #{n} cannot arrive: it is not there")
        end
    end
  end

  # A signal that the script cannot keep: it came with the step that
  # sent it.
  defp take(%{do: :came, sent: n, from: p, to: q}, s) do
    unless is_map_key(s.completed, n),
      do: cannot(s, "a signal of step #{n} cannot arrive: step #{n} has not run")

    if is_map_key(s.pids, p) and is_map_key(s.pids, q) do
      behind = ask(s, s.where[p], {:kept, s.pids[p], s.pids[q]})

      if m = Enum.find_value(s.held, fn {m, at} -> m < n and at in behind && m end),
        do:
          cannot(
            s,
            "a signal of step #{n} cannot arrive: the message of step #{m}, which #{p} sent #{q} before it, has not. The BEAM keeps the order of the signals of one process to another"
          )
    end

    s
  end

  # A reply already delivered ahead of a later packet is in the
  # suspended caller's mailbox. OTP will consume it at gl_reply.
  defp take(%{do: :arrive, lock: "gl_arrive", proc: p, over: pair}, s)
       when is_map_key(s.early_locks, {pair, p}) do
    %{s | early_locks: Map.delete(s.early_locks, {pair, p})}
  end

  # The lock server has this request since an earlier step, where it
  # was ahead of what arrived then: it has answered.
  defp take(%{do: :arrive, lock: "gl_decide", given: _} = step, s) do
    {from, to} = step.over

    if Wire.ask({:queued?, from, to, step.want}) do
      take(Map.delete(step, :given), s)
    else
      replied(step, s)
      s
    end
  end

  # A report of a name server, or its request to disconnect, arrives, and
  # the server that gets it handles it. (That can close the connection:
  # no marker of the script goes behind it.)
  defp take(%{do: :partition, over: {from, to}} = step, s) do
    s = if step[:kept], do: take(Map.merge(step, step.kept), s), else: s
    report = args(step.report, s)
    want = {:partition, report}
    barrier = {:disconnect, s.agents[from], s.peers[to]}

    case Wire.ask({:arrive, from, to, want, step.flying, [], barrier, @time}) do
      {:ok, _} -> :ok
      {:error, text} -> cannot(s, "the signal #{inspect(want)} cannot arrive: #{text}")
    end

    s = let(s, to, report)

    # The server ignores the request, and the connection stays: it would
    # have asked its net_kernel to end it.
    if step.stays do
      call(s, to, :sys, :get_state, [:net_kernel])
      Process.sleep(100)

      for {a, b} <- [{from, to}, {to, from}],
          long(s, b) not in ask(s, a, :nodes),
          do: cannot(s, "the ignored request to disconnect has ended the connection")
    end

    s
  end

  # a signal between two nodes arrives
  defp take(%{do: :arrive} = step, s) do
    {from, to} = step.over

    if step[:sent] && not Map.has_key?(s.completed, step.sent),
      do:
        cannot(s, "the signal #{inspect(step.want)} cannot arrive: step #{step.sent} has not run")

    # Wire.same?/3 requires a resolver kill from the node of the
    # designated process. Waiting cannot change which node it runs on.
    case step.want do
      {:gnexit, owner, _} ->
        unless Enum.any?(s.names, fn {pid, p} -> p == owner and node(pid) == long(s, from) end),
          do:
            cannot(
              s,
              "the signal #{inspect(step.want)} cannot arrive: #{owner} is not on #{from}"
            )

      _ ->
        :ok
    end

    # Requests that the lock server of `to` handles before one that
    # arrives in this step, ahead of the trace: its own node's, kept back
    # until now.
    for caller <- Map.get(step, :release, []) do
      if ask(s, s.where[caller], {:local_lock, s.pids[caller]}) != :ok,
        do: cannot(s, "#{caller} has no pending local lock request")
    end

    s = %{s | barrier: s.barrier + 1}
    barrier = {s.barrier, s.agents[from], s.peers[to]}

    s =
      case Wire.ask({:arrive, from, to, step.want, step.flying, step.early, barrier, @time}) do
        {:ok, early} ->
          for {:lock_reply, _, caller} <- early, reduce: s do
            acc -> put_in(acc.early_locks[{step.over, caller}], true)
          end

        {:error, text} ->
          cannot(s, "the signal #{inspect(step.want)} cannot arrive: #{text}")
      end

    case ask(s, to, {:barrier, s.barrier, @time}) do
      :ok ->
        # A decision precedes a possible disconnect. Wait for the
        # server to answer, keeping the reply on the wire until gl_arrive.
        if step[:lock] == "gl_decide", do: replied(step, s)

        if Map.has_key?(step, :worker) do
          case ask(s, to, {:worker, s.pids[step.proc], @time}) do
            pid when is_pid(pid) -> known(s, step.worker, to, pid)
            _ -> cannot(s, "no erpc worker on #{to}")
          end
        else
          s
        end

      other ->
        cannot(s, "the node #{to} did not take the signal in: #{inspect(other)}")
    end
  end

  # two nodes connect because a process has sent something
  defp take(%{do: :connect} = step, s) do
    for pair <- step.links, do: Wire.ask({:allow, pair})
    links(s, step.links)
    for pair <- step.links, do: Wire.ask({:forbid, pair})
    s
  end

  defp take(%{do: :turn, op: "terminate", proc: p} = step, s) do
    mailbox(step, s)

    # The system reply is sent before the callback. Leave the server at
    # its entry so that the reply can arrive before its first effect.
    entered =
      case s.at[p] do
        {:enter, _, _} = stop -> {{:stop, stop}, s}
        _ -> go(step, p, nil, s)
      end

    case entered do
      {{:stop, {:enter, :terminate, [reason | _]} = stop}, s} ->
        same(s, "#{p} terminates with", step.value, reason)
        put_in(s.at[p], stop)

      {other, s} ->
        cannot(s, "#{p} did not enter terminate: #{inspect(other)}")
    end
  end

  defp take(%{do: :turn, op: "ack", proc: p} = step, s) do
    others = mailbox(step, s)
    s = perform("ack", nil, step, p, s)
    if others not in [:ok, []], do: passed_over(others, step, p, s)
    s
  end

  defp take(%{do: :turn} = step, s) do
    p = step.proc
    if s.where[p] == nil, do: cannot(s, "#{p} has not been started")
    others = mailbox(step, s)
    reached = reach(step, p, s)
    if others not in [:ok, []], do: passed_over(others, step, p, s)

    case {step.op, reached} do
      {"ends", {{:dead, reason}, s}} ->
        same(s, "#{p} ends with", step.value, settle(norm(reason, s), step.value))
        s

      # (an :erpc worker's answer is the reason it ends with: a model that
      # has it end with that reason has no return before)
      {"ends", {{:before, "ret", _, nil}, s}} when not is_map_key(s.callback, p) ->
        case go(step, p, nil, s) do
          {{:dead, reason}, s} ->
            same(s, "#{p} ends with", step.value, settle(norm(reason, s), step.value))
            s

          {other, s} ->
            cannot(s, "#{p} has returned, and then: #{inspect(other)}")
        end

      {op, {{:dead, reason}, s}} ->
        cannot(s, "#{p} has ended with #{inspect(reason)}, before #{op}")

      {wanted, {{:before, op, args, loc} = stop, s}}
      when op == wanted or {wanted, op} == {"spawn", "start"} ->
        if step.loc && loc && step.loc != loc,
          do: cannot(s, "#{p} is at #{op} in #{loc}, not in #{step.loc}")

        case {op, step.value, args} do
          {"gl_contact", [site, _, _], [real, tag]} ->
            same(s, "#{p}, lock site:", site, real)
            :ok = Wire.ask({:lock_alias, tag, s.pids[p]})

          {"gl_available", [{key, _}], [resource]} ->
            same(s, "#{p}, lock resource:", key, resource)

          {_, :any, _} ->
            :ok

          _ ->
            same(s, "#{p}, #{op}:", step.value, value(op, args))
        end

        perform(op, stop, step, p, s)

      {op, {{:before, other, args, loc}, s}} ->
        cannot(s, "#{p} is about to do #{other} #{inspect(norm(args, s))} (#{loc}), not #{op}")
    end
  end

  defp soon, do: :erlang.monotonic_time(:millisecond) + @time

  # The name server of `site` handles one message of the kind `class`,
  # which it is held in front of, or comes to.
  defp let(s, site, class) do
    class = args(class, s)
    done = ask(s, site, {:gn_pass, class})
    let(s, site, class, done, soon())
    s
  end

  defp let(s, site, class, done, until) do
    case ask(s, site, {:gn_done, class}) do
      {n, _} when n == done + 1 ->
        :ok

      {n, _} when n > done ->
        cannot(s, "the name server of #{site} has handled #{words(class, s)} more than once")

      {_, [other]} when other != class ->
        cannot(
          s,
          "the name server of #{site} is to handle #{words(class, s)}, and has #{words(other, s)} before it"
        )

      _ ->
        if :erlang.monotonic_time(:millisecond) > until,
          do: cannot(s, "the name server of #{site} has not got #{words(class, s)}")

        Process.sleep(2)
        let(s, site, class, done, until)
    end
  end

  defp held_at(s, site, class, until) do
    case ask(s, site, :name_server) do
      %{at: [^class]} ->
        :ok

      %{at: at} ->
        if :erlang.monotonic_time(:millisecond) > until,
          do:
            cannot(
              s,
              "the name server of #{site} has not come to #{words(class, s)}; it is at #{inspect(norm(at, s))}"
            )

        Process.sleep(2)
        held_at(s, site, class, until)
    end
  end

  defp exchange(%{begins: false}, s), do: s

  # Two nodes exchange their names. One of the two begins: it takes the
  # lock on both nodes and tells the other one, which is let go when it has
  # been told. (Of a node that has just been connected to two others each of
  # the two could be the next. If both were let go, it could take the other
  # one.) `asks`: the one that has to begin, if the connection ends during
  # the exchange. It connects the two again.
  defp exchange(%{sites: sites, keeps: keeps, asks: asks}, s) do
    if s.gn_exchange != nil, do: cannot(s, "names are exchanged already")
    :ok = Wire.ask({:keep, keeps})
    first = asks || Enum.min_by(meet(s, sites, soon()), fn {_, n} -> n end) |> elem(0)
    [other] = sites -- [first]
    :ok = ask(s, first, {:locker, :go})
    told(s, first, other, soon())
    :ok = ask(s, other, {:locker, :go})
    %{s | gn_exchange: :begun}
  end

  # with how many nodes each of the two is about to exchange its names
  defp meet(s, [a, b] = sites, until) do
    [as, bs] = for site <- sites, do: ask(s, site, :name_server).pending

    cond do
      long(s, b) in as and long(s, a) in bs ->
        [{a, length(as)}, {b, length(bs)}]

      :erlang.monotonic_time(:millisecond) > until ->
        cannot(s, "the name servers of #{a} and #{b} do not begin to exchange names")

      true ->
        Process.sleep(2)
        meet(s, sites, until)
    end
  end

  defp told(s, a, b, until) do
    unless long(s, a) in ask(s, b, :name_server).told do
      if :erlang.monotonic_time(:millisecond) > until,
        do: cannot(s, "the name server of #{a} does not begin to exchange names with #{b}")

      Process.sleep(2)
      told(s, a, b, until)
    end
  end

  defp decided(sites, s) do
    for site <- sites, do: held_at(s, site, :decided, soon())
    for site <- sites, do: let(s, site, :decided)
  end

  # the name server of `site` has been told of the end of p
  defp ended(s, site, p, flying, until) do
    unless s.pids[p] in ask(s, site, :name_server).ended do
      if :erlang.monotonic_time(:millisecond) > until,
        do: cannot(s, "the name server of #{site} is not told that #{p} has ended")

      :ok = Wire.ask({:flush, flying})
      Process.sleep(2)
      ended(s, site, p, flying, until)
    end
  end

  defp await_kill(s, from, loser, until) do
    # (the node's name in the script is that of the scenario)
    from = Map.get(s.short, from, from)

    unless {from, loser} in Wire.ask(:reports).kills do
      if :erlang.monotonic_time(:millisecond) > until,
        do: cannot(s, "the name server of #{from} has not had #{loser} killed")

      Process.sleep(2)
      await_kill(s, from, loser, until)
    end
  end

  defp answered(s, p, until) do
    case ask(s, s.where[p], {:mailbox, s.pids[p]}) do
      {:alive, %{messages: messages}} ->
        unless Enum.any?(messages, &match?({[:alias | _], _}, &1)) or
                 Enum.any?(messages, &match?({ref, _} when is_reference(ref), &1)) do
          if :erlang.monotonic_time(:millisecond) > until,
            do: cannot(s, "#{p} has no answer from :global")

          Process.sleep(2)
          answered(s, p, until)
        end

      # (nobody is there to take the answer)
      _ ->
        :ok
    end
  end

  # the lock of an exchange is given back
  defp unlocked(s, site, until) do
    server = ask(s, site, :name_server)

    if server.locked do
      if server.held != nil or :erlang.monotonic_time(:millisecond) > until,
        do: cannot(s, "the name server of #{site} is still locked after the exchange of names")

      Process.sleep(2)
      unlocked(s, site, until)
    end
  end

  # ... and the process that had it has asked for all of that
  defp done(s, site, until) do
    unless ask(s, site, :name_server).done do
      if :erlang.monotonic_time(:millisecond) > until,
        do: cannot(s, "the name server of #{site} is not done with the exchange of names")

      Process.sleep(2)
      done(s, site, until)
    end
  end

  # After each step: what the name servers have, and what they have sent
  # each other that has not arrived, is what the model has.
  defp name_servers(%{gn: want} = step, s, until) do
    servers = for {node, _} <- s.peers, do: {node, ask(s, node, :name_server)}
    # (after an exchange that has lost its connection: whose lock is still
    # to be given back)
    waits = for {node, %{done: false}} <- servers, node in s.gn_unlocking, do: node
    s = %{s | gn_unlocking: waits}

    seen =
      for {node, server} <- servers, into: %{} do
        {node,
         %{
           known: server.known |> norm(s) |> Enum.sort(),
           downs: server.downs |> norm(s) |> Enum.sort(),
           names: norm(server.names, s)
         }}
      end

    kept = Wire.ask(:reports)

    # (a lock that nobody has in the trace; while somebody has it the
    # nodes on which it is are not compared)
    locked = for {node, %{locked: true}} <- servers, want.unlocked, do: node
    over = want.unlocked and (s.gn_exchange != nil or s.gn_unlocking != [])

    real = %{
      servers: seen,
      packets: Enum.sort(norm(kept.packets, s)),
      kills: kept.kills,
      unlocked: if(locked == [] and not over, do: want.unlocked, else: {:locked, locked})
    }

    if real != want do
      # Only the name server writes its tables. Incoming reports and
      # DOWNs can still queue while it is held, so never use their
      # absence to end the wait. Only the script can end gn_exchange.
      blocked =
        Enum.any?(servers, fn {node, server} ->
          server.held != nil and
            (seen[node].known != want.servers[node].known or
               seen[node].names != want.servers[node].names or
               (want.unlocked and server.locked))
        end)

      if blocked or (want.unlocked and s.gn_exchange != nil) or
           :erlang.monotonic_time(:millisecond) > until,
         do: cannot(s, differs(real, want))

      Process.sleep(2)
      # (what they have sent since then may have to pass)
      :ok = Wire.ask({:flush, step.flying})
      name_servers(step, s, until)
    else
      %{s | gn_seen: real}
    end
  end

  defp differs(real, want) do
    nodes =
      for {node, had} <- Enum.sort(real.servers),
          {key, text} <- [
            known: "lists the nodes",
            downs: "has still to handle the end of the connections to",
            names: "has the names"
          ],
          had[key] != want.servers[node][key],
          do:
            "the name server of #{node} #{text} #{short(had[key])}, not #{short(want.servers[node][key])}"

    more =
      for {from, to, report} <- real.packets -- want.packets,
          do:
            "#{inspect(report)} of the name server of #{from} is on its way to #{to}, and the trace has no such report"

    less =
      for {from, to, report} <- want.packets -- real.packets,
          do: "#{inspect(report)} of the name server of #{from} is not on its way to #{to}"

    kills =
      if real.kills != want.kills,
        do: [
          "the resolvers of the name servers have sent the kills #{inspect(real.kills)}, not #{inspect(want.kills)}"
        ],
        else: []

    locks =
      case real.unlocked do
        {:locked, []} ->
          ["an exchange of names has not ended: its lock has not been released"]

        {:locked, nodes} ->
          [
            "the name server of #{Enum.join(nodes, " and ")} still has the lock of :global, and nobody has it in the trace"
          ]

        _ ->
          []
      end

    hd(nodes ++ more ++ less ++ kills ++ locks)
  end

  defp words(class, s) do
    case norm(class, s) do
      {:nodedown, node} -> "the end of the connection to #{node}"
      {:down, name} -> "the end of the process with the name #{inspect(name)}"
      {:lost_connection, a, b} -> "the report that #{a} has lost its connection to #{b}"
      {:remove_connection, node} -> "the request of #{node} to disconnect"
      {:write, name, nil} -> "the removal of the name #{inspect(name)}"
      {:write, name, {_, p}} -> "the registration of #{inspect(name)} for #{p}"
      :decided -> "the decision of its resolver"
      :apply -> "the exchanged names"
    end
  end

  # The answer of the lock server is on its way back (or, ahead of
  # something else, with the caller already).
  defp replied(%{over: {from, to}} = step, s) do
    unless is_map_key(s.early_locks, {{to, from}, step.proc}) do
      case Wire.ask({:await_reply, to, from, step.proc, @time}) do
        :pending -> :ok
        {:error, text} -> cannot(s, "the lock server on #{to} did not reply: #{text}")
      end
    end
  end

  # Lets p go on to its next stop before a call.
  defp reach(step, p, s) do
    case s.at[p] do
      {:before, op, _, _} = stop when op not in ["receive", "timed_out"] ->
        reached({{:stop, stop}, s}, step, p)

      {:enter, _, _} = stop ->
        reached({{:stop, stop}, %{s | at: Map.delete(s.at, p)}}, step, p)

      _ ->
        go(step, p, nil, %{s | at: Map.delete(s.at, p)}) |> reached(step, p)
    end
  end

  defp reached({{:stop, {:enter, name, args}}, s}, step, p) do
    case step.enter do
      nil ->
        :ok

      {:handle_event, event} when name == :handle_event ->
        [type, content, state, data] = args
        same(s, "#{p}, event:", event, {type, content})
        same(s, "#{p}, state:", norm(s.states[p], s), {state, data})

      {^name, arg} ->
        same(s, "#{p}, #{name}:", arg, hd(args))

      {other, _} ->
        cannot(s, "#{p} is called with #{name}, not with #{other}")
    end

    s = put_in(s.callback[p], name)
    go(step, p, nil, s) |> reached(%{step | enter: nil}, p)
  end

  # (calls that the model takes together with the step behind them: nobody
  # has seen the table yet, or there is nothing to be seen)
  defp reached({{:stop, {:before, op, _, loc}}, s}, %{op: wanted, loc: at} = step, p)
       when op in ["make_ref", "unique_int", "alias", "ets"] and
              (op != wanted or (at != nil and loc != at)) do
    case go(step, p, nil, s) do
      {{:stop, :after}, s} -> go(step, p, nil, s) |> reached(step, p)
      {other, s} -> cannot(s, "#{p} has done #{op}, and then: #{inspect(other)}")
    end
  end

  # (a server that ends runs its terminate/2 to the end)
  defp reached({{:stop, {:before, "ret", _, _}}, s}, %{op: "ends"} = step, p)
       when :erlang.map_get(p, :erlang.map_get(:callback, s)) == :terminate,
       do: go(step, p, nil, s) |> reached(step, p)

  defp reached({{:stop, stop}, s}, _step, _p), do: {stop, s}
  defp reached({{:dead, _} = dead, s}, _step, _p), do: {dead, s}

  defp reached({{:late, at}, s}, _step, p),
    do: cannot(s, "#{p} does not come to its next step: #{inspect(at)}")

  defp reached({:waiting, s}, _step, p), do: cannot(s, "#{p} waits in a receive")

  defp go(step, p, value, s, wait \\ false) do
    time = @time + Map.get(step, :after, 0)
    waiting = if wait and step.born != [], do: :child, else: wait
    {result, born} = ask(s, s.where[p], {:go, s.pids[p], value, waiting, time})

    if length(born) != length(step.born) and (born != [] or wait) and step.born != [] do
      cannot(s, "#{p} has started #{length(born)} processes, not #{length(step.born)}")
    end

    if born != [] and step.born == [], do: cannot(s, "#{p} has started a process")

    s =
      Enum.reduce(Enum.zip(step.born, born), s, fn {name, pid}, s ->
        known(s, name, s.where[p], pid)
      end)

    {result, s}
  end

  # what the process does at its stop, and where it is then
  defp perform("start_timer", {_, _, [ms, _, msg], _}, step, p, s) do
    if step.timer != step.n, do: cannot(s, "the timer of this step is not #{step.timer}")

    case go(step, p, nil, s) do
      {{:stop, {:timer, ref}}, s} when is_reference(ref) ->
        timer = %{ref: ref, message: msg, proc: p, ms: ms}
        s = put_in(s.timers[step.timer], timer)
        put_in(s.at[p], :after)

      _ ->
        cannot(s, "#{p} did not start a timer")
    end
  end

  defp perform("cancel_timer", {_, _, [ref], _}, step, p, s) do
    if started(s, step.timer).ref != ref, do: cannot(s, "#{p} cancelled a different timer")

    case go(step, p, nil, s) do
      {{:stop, {:timer, result}}, s} ->
        same(s, "#{p}, timer cancelled:", step.answer != false, result != false)
        s = %{s | timers: Map.delete(s.timers, step.timer)}
        put_in(s.at[p], :after)

      _ ->
        cannot(s, "#{p} did not cancel its timer")
    end
  end

  defp perform("receive", stop, _step, p, s), do: put_in(s.at[p], stop)
  defp perform("timed_out", stop, _step, p, s), do: put_in(s.at[p], stop)

  defp perform("ret", {_, _, [result], _}, step, p, s) do
    s =
      if is_map_key(s.callback, p),
        do: state(s, p, s.callback[p], result),
        else: put_in(s.results[p], result)

    case go(step, p, nil, s, true) do
      {:waiting, s} ->
        %{s | at: Map.delete(s.at, p)}

      # (init/1 has given no server: the process removes its global name)
      {{:stop, {:before, "gn_remove", _, _} = stop}, s} when is_map_key(step, :unname) ->
        put_in(s.at[p], stop)

      # (terminate/2, where the model has the process end at once)
      {{:stop, {:enter, :terminate, _}} = stop, s}
      when :erlang.is_map_key(p, :erlang.map_get(:ends_now, step)) ->
        _ = reached({stop, s}, %{step | op: "ends", enter: nil}, p)
        s

      {{:stop, {:enter, _, _} = stop}, s} ->
        put_in(s.at[p], stop)

      {{:dead, _}, s} ->
        s

      {other, s} ->
        cannot(s, "#{p} has returned, and then: #{inspect(other)}")
    end
  end

  defp perform(op, _, step, p, s) when op in ["gl_available", "gl_contact", "gl_set", "gl_del"] do
    for pair <- step.allow, do: Wire.ask({:allow, pair})
    {result, s} = go(step, p, nil, s)
    for pair <- step.allow, do: Wire.ask({:forbid, pair})

    case {op, result} do
      {"gl_available", {:stop, {:gl_probe, rows}}} ->
        [{_, requester}] = step.value
        available = Enum.all?(rows, fn {_, owner, _} -> norm(owner, s) == requester end)
        same(s, "local lock check:", step.answer, available)

      {"gl_contact", {:stop, {:gl_sent, action, id}}} ->
        same(s, "lock request:", tl(step.value), [action, id])

      {_, {:stop, {:gl_local, ok}}} ->
        same(s, "local lock:", step.answer, ok)

      _ ->
        cannot(s, "#{p} did not finish #{op}: #{inspect(result)}")
    end

    put_in(s.at[p], :after)
  end

  # A scope or name operation that raised has no return value.
  # Check the exception before the caller runs its handler. When no
  # handler exists, died/2 checks the exit reason at the end of the step.
  defp perform(op, _, %{raises: expected} = step, p, s) do
    value = if expected == :uncaught, do: :ending

    case go(step, p, value, s) do
      {{:stop, {:raised, kind, reason}}, s} ->
        same(s, "#{p}, #{op} raised", expected, {kind, reason})
        put_in(s.at[p], :after)

      {{:dead, _}, s} when expected == :uncaught ->
        s

      {other, s} ->
        cannot(s, "#{p} did not raise in #{op}: #{inspect(other)}")
    end
  end

  defp perform("gn_" <> _, stop, %{defer: true}, p, s), do: put_in(s.at[p], stop)

  # The registrar of the caller's node takes the lock of :global and asks
  # the servers; each is held in front of its request until the step in
  # which it handles that. The caller waits for the answer.
  defp perform("gn_" <> _ = op, _, %{pending: true} = step, p, s) do
    for pair <- step.allow, do: Wire.ask({:allow, pair})
    {result, s} = go(step, p, nil, s, true)
    for pair <- step.allow, do: Wire.ask({:forbid, pair})

    if result != :waiting, do: cannot(s, "#{p} does not wait in #{op}: #{inspect(result)}")

    %{
      s
      | at: Map.delete(s.at, p),
        gn_calls: Map.put(s.gn_calls, p, :begun),
        gn_answers: Map.put(s.gn_answers, p, step.answer)
    }
  end

  defp perform("gn_" <> _ = op, _, step, p, s) when op != "gn_choice" do
    for pair <- step.allow, do: Wire.ask({:allow, pair})
    # (a change of names on this node alone is one step of the trace)
    lets = for {site, class} <- step.lets, do: {site, args(class, s)}

    for {site, _} <- lets, other = ask(s, site, :held), {site, other} not in lets do
      cannot(s, "the name server of #{site} is held before #{words(other, s)}")
    end

    lets = for {site, class} <- lets, do: {site, class, ask(s, site, {:gn_pass, class})}
    {result, s} = go(step, p, nil, s)
    for pair <- step.allow, do: Wire.ask({:forbid, pair})

    for {site, class, done} <- lets do
      if elem(ask(s, site, {:gn_done, class}), 0) != done + 1,
        do: cannot(s, "the name server of #{site} has not handled #{words(class, s)}")
    end

    case result do
      {:stop, {:global, answer}} ->
        if op == "gn_names" do
          if Enum.sort(norm(answer, s)) != Enum.sort(step.answer),
            do: cannot(s, "#{p} saw different global names")
        else
          same(s, "#{p}, #{op} returned", step.answer, answer)
        end

        put_in(s.at[p], :after)

      other ->
        cannot(s, "#{p} did not finish #{op}: #{inspect(other)}")
    end
  end

  defp perform("pg_new", _, step, p, s) do
    site = s.where[p]
    :ok = ask(s, site, {:scope, s.pids[p], false})
    result = go(%{step | born: []}, p, nil, s)
    :ok = ask(s, site, {:scope, s.pids[p], true})

    case result do
      {{:stop, {:pg, {:ok, pid}}}, s} when step.born != [] ->
        [name] = step.born
        s = known(%{s | scopes: [pid | s.scopes]}, name, site, pid)
        put_in(s.at[p], :after)

      {{:stop, {:pg, result}}, s} when step.born == [] ->
        same(s, "pg start_link:", step.answer, result)
        put_in(s.at[p], :after)

      {other, _} ->
        cannot(s, "pg scope did not start: #{inspect(other)}")
    end
  end

  defp perform("pg_" <> _ = op, _, step, p, s) when op != "pg_choice" do
    # Writes call the scope. Reads go straight to its ETS table.
    if op in ["pg_join", "pg_leave"] do
      :ok = ask(s, s.where[p], {:resume_scope, hd(step.value)})
    end

    case go(step, p, nil, s) do
      {{:stop, {:pg, result}}, s} ->
        cond do
          op == "pg_groups" ->
            if Enum.sort(norm(result, s)) != Enum.sort(step.answer),
              do: cannot(s, "#{p} saw different pg groups")

          # (the program does not see the order, and the trace has none)
          step[:any_order] && Enum.sort(norm(result, s)) == Enum.sort(step.answer) ->
            :ok

          true ->
            same(s, "#{p}, #{op}:", step.answer, result)
        end

        put_in(s.at[p], :after)

      {other, _} ->
        cannot(s, "#{p} did not finish #{op}: #{inspect(other)}")
    end
  end

  defp perform(op, _stop, step, p, s) do
    for pair <- step.allow, do: Wire.ask({:allow, pair})
    for pair <- step.forbid, do: Wire.ask({:forbid, pair})

    value =
      case op do
        "choose" -> {:value, args(step.answer, s)}
        "stop" when not s.c.auto_connect -> :never
        op when op in ["node_stop", "node_start"] -> {:value, :ok}
        _ when is_map_key(step, :hold) -> {:hold, s.pids[step.receiver]}
        _ when is_map_key(step.ends_now, p) -> :ending
        _ -> nil
      end

    can_wait = op in ["call", "start", "stop", "ack", "choose"]

    s =
      case go(step, p, value, s, can_wait) do
        {{:stop, {:held, at}}, s} -> put_in(%{s | held: Map.put(s.held, step.n, at), kept: s.kept + 1}.at[p], :after)
        {{:stop, :after}, s} when is_map_key(step, :hold) -> cannot(s, "the script could not keep this message: its receiver was not found")
        {{:stop, :after}, s} -> put_in(s.at[p], :after)
        {:waiting, s} -> %{s | at: Map.delete(s.at, p)}
        {{:stop, stop}, s} when can_wait -> put_in(s.at[p], stop)
        {{:dead, _}, s} -> s
        {other, s} -> cannot(s, "#{p} has done #{op}, and then: #{inspect(other)}")
      end

    for pair <- step.allow, do: Wire.ask({:forbid, pair})
    s
  end

  # The timer is over and its message, with its own reference (which
  # norm/2 would not tell from another one), is in the mailbox.
  defp await_timer(s, id, timer, until) do
    p = timer.proc

    case ask(s, s.where[p], {:timer, s.pids[p], timer.ref}) do
      {false, [message]} ->
        same(s, "#{p}, the message of its timer:", norm(timer.message, s), message)

      {left, messages} ->
        if :erlang.monotonic_time(:millisecond) >= until,
          do:
            cannot(
              s,
              "the timer of step #{id} does not fire: #{inspect(left)} ms are left, and #{p} has #{length(messages)} messages of it"
            )

        Process.sleep(2)
        await_timer(s, id, timer, until)
    end
  end

  defp started(s, id) do
    case s.timers do
      %{^id => timer} -> timer
      _ -> cannot(s, "there is no timer of step #{inspect(id)} that is still to fire")
    end
  end

  # After each step: a timer that the trace has fire later has not fired.
  # (After the step that starts it, and when time passes, it may: the next
  # step can be the one in which it does.)
  defp timers(%{do: :tick}, s), do: s

  defp timers(step, s) do
    s = %{s | timers: Map.reject(s.timers, fn {_, t} -> is_map_key(s.ended, t.proc) end)}

    for {id, timer} <- s.timers, id != step.n do
      case ask(s, s.where[timer.proc], {:timer, s.pids[timer.proc], timer.ref}) do
        {left, []} when is_integer(left) ->
          :ok

        _ ->
          cannot(
            s,
            "the timer of #{timer.ms} ms that #{timer.proc} started at step #{id} has fired by now, and the trace does not have it fire up to this step: the machine was too slow for this timer"
          )
      end
    end

    if n = step[:timeouts] do
      case ask(s, s.where[step.proc], {:timeouts, s.pids[step.proc]}) do
        ^n -> :ok
        real -> cannot(s, "#{step.proc} waits with #{real} timeouts in its mailbox, not #{n}")
      end
    end

    s
  end

  # The members of a group with those whose order the trace does not know
  # in one order.
  defp untied(groups, step) do
    for {group, sizes} <- step[:ties] || %{}, reduce: groups do
      groups ->
        with %{^group => members} <- groups,
             true <- length(members) == Enum.sum(sizes) do
          {[], sorted} =
            Enum.reduce(sizes, {members, []}, fn n, {rest, done} ->
              {tie, rest} = Enum.split(rest, n)
              {rest, done ++ Enum.sort(tie)}
            end)

          Map.put(groups, group, sorted)
        else
          _ -> groups
        end
    end
  end

  # Advance only the peer queue consumed by PgDeliver. Discovery can
  # still be on its way, and a disconnect can remove members without
  # any packet at all.
  defp await_pg(step, s, until) do
    site = s.where[step.proc]
    result = ask(s, site, {:membership, step.scope})
    groups = norm(result, s)

    if untied(groups, step) == untied(step.groups, step) do
      s
    else
      # pg.join is synchronous and only accepts local pids. No local
      # join runs while we wait for this peer. A missing remote member
      # or the removal of a member can still be on its way.
      for {group, members} <- step.groups,
          {:"$pid", name} = pid <- members,
          s.where[name] == site,
          pid not in Map.get(groups, group, []) do
        cannot(s, "pg membership: an update from #{step.from} cannot add #{name} on #{site}")
      end

      if :erlang.monotonic_time(:millisecond) >= until,
        do: same(s, "pg membership:", step.groups, result)

      :ok = Wire.ask({:flush, step.flying})
      barrier = {s.barrier + 1, s.agents[step.from], s.peers[site]}

      case Wire.ask({:pg, step.from, site, s.pids[step.proc], step.flying, barrier}) do
        {:ok, _} ->
          s = %{s | barrier: s.barrier + 1}

          case ask(s, site, {:barrier, s.barrier, @time}) do
            :ok -> await_pg(step, s, until)
            other -> cannot(s, "#{site} did not take the pg update in: #{inspect(other)}")
          end

        :waiting ->
          Process.sleep(5)
          await_pg(step, s, until)

        {:error, text} ->
          cannot(s, "pg update from #{step.from} cannot arrive: #{text}")
      end
    end
  end

  # what a call says of the model's step: the message, or the value
  defp value(op, [name, pid]) when op in ["gn_register", "gn_replace"],
    do: [name, pid, {:global, :random_exit_name}]

  defp value("stop", [to]), do: [to, :normal]
  defp value("stop", [to, reason | _]), do: [to, reason]
  defp value("ret", [result]), do: result
  defp value(op, [_, message | _]) when op in ["call", "cast", "send", "reply"], do: message
  defp value(_op, args), do: args

  # The message the model's process takes has to be the one that the real
  # one takes: the first of its mailbox for a server, and for a receive
  # with nothing before it but what is before it in the model.
  defp mailbox(%{box: box, proc: p} = step, s) do
    case s.at[p] do
      {:stop_down, to, m} ->
        # Nothing of the node is compared here (blind/2): only that the
        # trace has what OTP's code can have at this place. Only
        # proc_lib.stop has its own monitor ahead of sys.terminate's.
        down = {:DOWN, :"$ref", :process, to, :noconnection}
        before = if m == :sys, do: [], else: [down]
        same(s, "#{p}, disconnected stop:", box, {:after, before, down})
        :ok

      _ when box == nil ->
        :ok

      _ ->
        until = :erlang.monotonic_time(:millisecond) + @time
        mailbox(box, p, step, until, s)
    end
  end

  defp mailbox(box, p, step, until, s) do
    case ask(s, s.where[p], {:mailbox, s.pids[p]}) do
      {:dead, reason} ->
        cannot(s, "#{p} has ended with #{inspect(reason)}")

      {:alive, info} ->
        real = norm(info.messages, s)
        delivery(step, s, real)

        again = fn ->
          if :erlang.monotonic_time(:millisecond) > until, do: cannot(s, box_text(box, p, real))
          Process.sleep(5)
          mailbox(box, p, step, until, s)
        end

        cond do
          # (a server that has been given its next message already)
          match?({:enter, _, _}, s.at[p]) and elem(box, 0) == :first -> :ok
          elem(box, 0) == :after -> others(box, real, step, s) || again.()
          fits?(box, real) -> :ok
          true -> again.()
        end
    end
  end

  # The controller cannot release a packet while it waits for this
  # mailbox. A real timer, however, can still fire on its own. Only rule
  # out a timer message when the fire step already observed another one.
  # These checks can only refuse a trace. Still test the real mailbox.
  defp delivery(%{delivery: {kind, n}, proc: p, box: box}, s, real) do
    case {kind, s.completed[n]} do
      {needed, done} when needed in [:arrive, :connect] and done != needed ->
        cannot(s, box_text(box, p, real) <> ". The delivery at step #{n} has not run")

      {:timer, {:timer, ^p, message}} ->
        expected = elem(box, tuple_size(box) - 1)

        if expected != {:timeout, :"$ref", norm(message, s)},
          do:
            cannot(
              s,
              box_text(box, p, real) <> ". The timer fired with another message at step #{n}"
            )

      _ ->
        :ok
    end
  end

  defp delivery(_, _, _), do: :ok

  defp fits?({:first, message}, real), do: match?([m | _] when m == message, real)
  defp fits?({:among, message}, real), do: message in real
  defp fits?({:only, messages}, real), do: real == messages

  # A receive: what is before the message and is not in the model, if the
  # trace says that there is something (`others`, the reasons).
  defp others({:after, before, message}, real, step, s) do
    # Until a spawn request reaches the peer, the model may use a
    # carrier pid on that node for the lost request.
    also =
      case message do
        {:DOWN, ref, :process, {:"$pid", name}, :noconnection} ->
          {:spawn_reply, ref, :error, :noconnection, s.where[name]}

        {:DOWN, ref, :process, site, :noconnection} when is_atom(site) ->
          {:spawn_reply, ref, :error, :noconnection, site}

        {_tag, ref, :process, {:"$pid", name}, :noconnection} ->
          {:spawn_reply, ref, :error, :noconnection, s.where[name]}

        {_tag, ref, :process, site, :noconnection} when is_atom(site) ->
          {:spawn_reply, ref, :error, :noconnection, site}

        _ ->
          message
      end

    {ahead, rest} = Enum.split_while(real, &(&1 != message and &1 != also))
    others = ahead -- before
    if rest != [] and length(others) <= length(step.others), do: others
  end

  # The receive has to leave these where they are.
  defp passed_over(others, step, p, s) do
    case ask(s, s.where[p], {:mailbox, s.pids[p]}) do
      {:alive, info} when others != [] ->
        if others -- norm(info.messages, s) != [],
          do: cannot(s, "#{p} takes another message, and on real nodes #{hd(step.others)}")

      _ ->
        :ok
    end
  end

  defp box_text(box, p, real),
    do: "the mailbox of #{p} is #{inspect(real)}; the step needs #{inspect(box)}"

  defp died({p, reason}, s) do
    if s.pids[p] == nil, do: cannot(s, "#{p} has not been started")
    until = :erlang.monotonic_time(:millisecond) + @time
    same(s, "#{p} ends with", reason, settle(norm(dead(p, until, s), s), reason))
    put_in(s.ended[p], true)
  end

  # An :erpc worker ends by exit({ref, :return, value}) (or :throw, :exit,
  # :error): that is its answer. A model has it end with that reason, or
  # (the answer being its return value) normally. Both are this end.
  def settle({:"$erpc_reply", reason}, expected),
    do: if(expected == :normal, do: :normal, else: reason)

  def settle({:exit, reason}, {:exit, expected}), do: {:exit, settle(reason, expected)}
  def settle({:exit, {:"$erpc_reply", reason}}, _), do: {:exit, reason}
  def settle(real, _), do: real

  defp info(s, p), do: s.gone[p] || ask(s, s.where[p], {:info, s.pids[p]})

  defp dead(p, until, s) do
    case info(s, p) do
      {:dead, reason} when reason != :unknown ->
        reason

      _ ->
        if :erlang.monotonic_time(:millisecond) > until, do: cannot(s, "#{p} has not ended")
        Process.sleep(5)
        dead(p, until, s)
    end
  end

  # which nodes are connected, seen from both ends
  defp links(s, links, until \\ nil) do
    until = until || :erlang.monotonic_time(:millisecond) + 3 * @time

    seen =
      for {node, _} <- s.peers, into: %{} do
        {node, ask(s, node, :nodes) |> Enum.map(&s.short[&1]) |> Enum.sort()}
      end

    want =
      for {node, _} <- s.peers, into: %{} do
        {node, Enum.sort(for pair <- links, node in pair, do: hd(pair -- [node]))}
      end

    cond do
      seen == want ->
        :ok

      (s.step == "the end" and last_links(s.c) != links) or
          :erlang.monotonic_time(:millisecond) > until ->
        cannot(s, "the nodes are connected as #{inspect(seen)}, not as #{inspect(want)}")

      true ->
        Process.sleep(5) && links(s, links, until)
    end
  end

  # At the end there are no more steps that could change the topology
  # of the trace. Every such change had to be observed on both peers.
  defp last_links(c), do: Enum.reduce(c.steps, c.links, fn step, links -> step.links || links end)

  # the state of a server after a callback
  defp state(s, p, callback, result) do
    case {callback, result} do
      {:sm_init, {:ok, name, data}} ->
        put_in(s.states[p], {name, data})

      {:sm_init, {:ok, name, data, _}} ->
        put_in(s.states[p], {name, data})

      {:handle_event, {:next_state, name, data}} ->
        put_in(s.states[p], {name, data})

      {:handle_event, {:next_state, name, data, _}} ->
        put_in(s.states[p], {name, data})

      {:handle_event, {kind, data}} when kind in [:keep_state, :repeat_state] ->
        put_in(s.states[p], {elem(s.states[p], 0), data})

      {:handle_event, {kind, data, _}} when kind in [:keep_state, :repeat_state] ->
        put_in(s.states[p], {elem(s.states[p], 0), data})

      {:init, {:ok, state}} ->
        put_in(s.states[p], state)

      {:init, {:ok, state, _}} ->
        put_in(s.states[p], state)

      {:terminate, _} ->
        s

      {_, {:reply, _, state}} ->
        put_in(s.states[p], state)

      {_, {:reply, _, state, _}} ->
        put_in(s.states[p], state)

      {_, {:noreply, state}} ->
        put_in(s.states[p], state)

      {_, {:noreply, state, _}} ->
        put_in(s.states[p], state)

      {_, {:stop, _, state}} ->
        put_in(s.states[p], state)

      {_, {:stop, _, _, state}} ->
        put_in(s.states[p], state)

      _ ->
        s
    end
  end

  defp cannot(s, text), do: throw({:cannot, s.step, text})

  defp same(s, what, expected, real) do
    real = norm(real, s)
    if real != expected, do: cannot(s, "#{what} #{short(real)}, not #{short(expected)}")
  end

  defp short(term), do: inspect(term, limit: 40, printable_limit: 400)

  # A term of the nodes as the trace writes it: processes by their names,
  # nodes by those of the scenario, and no difference between two
  # references, two functions or two stack traces.
  def norm(term, s) do
    case term do
      p when is_pid(p) ->
        {:"$pid", Map.get(s.names, p, :unknown)}

      r when is_reference(r) ->
        :"$ref"

      [[:alias | a] | r] when is_reference(a) and is_reference(r) ->
        :"$ref"

      [:alias | r] when is_reference(r) ->
        :"$ref"

      f when is_function(f) ->
        :"$fun"

      a when is_atom(a) ->
        Map.get(s.short, a, a)

      [h | t] ->
        [norm(h, s) | norm(t, s)]

      {tag, :error, reason, stack} when is_reference(tag) and is_list(stack) ->
        {:"$ref", :error, norm(reason, s), if(trace?(stack), do: [], else: norm(stack, s))}

      # (the model has an empty stack trace)
      {reason, [{_, _, _, _} | _] = list} ->
        {norm(reason, s), if(trace?(list), do: [], else: norm(list, s))}

      t when is_tuple(t) ->
        t |> Tuple.to_list() |> Enum.map(&norm(&1, s)) |> List.to_tuple()

      %{} = m ->
        Map.new(:maps.to_list(m), fn {k, v} -> {norm(k, s), norm(v, s)} end)

      other ->
        other
    end
  end

  # (a stack trace of the BEAM names a file somewhere)
  defp trace?(list) do
    not List.improper?(list) and
      Enum.all?(list, fn
        {m, f, a, i} when is_atom(m) and is_atom(f) and (is_integer(a) or is_list(a)) ->
          is_list(i)

        _ ->
          false
      end) and Enum.any?(list, fn {_, _, _, i} -> List.keymember?(i, :file, 0) end)
  end

  # ---- the end

  # A registration can be visible on one node before the other name
  # servers have applied it. At a finished run all must have caught up.
  defp await_names(expected, s, until) do
    actual =
      for site <- Map.keys(s.peers),
          {name, pid} <- ask(s, site, :global_names),
          into: %{},
          do: {{site, norm(name, s)}, norm(pid, s)}

    if expected != actual do
      # A shared replay also checks the same names per server at the
      # end. Waiting cannot reconcile two different expectations.
      if (s.c.shared and expected != server_names(s.c.end_servers)) or
           :erlang.monotonic_time(:millisecond) >= until,
         do: cannot(s, "global names: #{short(actual)}, not #{short(expected)}")

      Process.sleep(5)
      await_names(expected, s, until)
    end
  end

  defp server_names(gn) do
    for {site, server} <- gn.servers,
        {name, pid} <- server.names,
        into: %{},
        do: {{site, name}, pid}
  end

  defp verdict(c, s) do
    s = timers(%{n: nil, do: :end}, %{s | step: "the end"})

    if c.finished and c.end_names != nil,
      do: await_names(c.end_names, s, :erlang.monotonic_time(:millisecond) + @time)

    if c.shared do
      links(s, c.end_links)
      # (a step of a name server that is missing at the end of the trace)
      flying = if c.steps == [], do: [], else: List.last(c.steps).flying
      name_servers(%{gn: c.end_servers, flying: flying}, s, soon())
    end

    if c.stuck, do: stuck(c, s)

    ends =
      for {name, expected} <- c.ends, into: %{} do
        real = settle(norm(ended(name, s), s), expected)
        IO.puts("#{name}: #{inspect(real, charlists: :as_lists)}")
        {name, {real, expected}}
      end

    same? = Enum.all?(ends, fn {_, {real, expected}} -> real == expected end)
    unless same?, do: IO.puts("the model ends with: #{inspect(Map.new(c.ends))}")

    asked? =
      Enum.all?(c.expect, fn {name, e} ->
        {real, _} = ends[name] || {nil, nil}

        case {e, real} do
          {:waiting, {:alive, _}} -> true
          {{:state, state}, {:alive, {:state, real}}} -> norm(args(state, s), s) == real
          {e, real} -> norm(args(e, s), s) == real
        end
      end)

    unless asked?, do: IO.puts("the scenario's replay: expects #{inspect(c.expect)}")

    # What the run has shown, one line for each level that is reached; the
    # last line is the highest one, or NOT REPRODUCED.
    if s.left_out > 0 do
      IO.puts(
        "#{s.left_out} steps of the name servers of :global were left out: this trace has no global name, and the nodes run with -connect_all false, where the name servers take no part"
      )
    end

    IO.puts(
      "TRACE MATCHED: every #{if s.left_out > 0, do: "other "}step of the trace was taken on the nodes" <>
        if(s.blind == [],
          do: "",
          else:
            " (of step #{Enum.join(s.blind, " and step ")} only the exit reason of the caller was observed)"
        )
    )

    if s.moved != [] do
      IO.puts(
        "Not in their place in the trace: step #{s.moved |> Enum.reverse() |> Enum.join(", step ")}. No process can see that: what it looked at had come in the order of the trace"
      )
    end

    level =
      cond do
        not (same? and asked?) ->
          "NOT REPRODUCED"

        true ->
          IO.puts("OUTCOME MATCHED: the processes end as in the last state of the model")
          # (the reason of an :erpc worker that has returned is its answer
          # and no crash, as RpcExit of the model has it)
          answered =
            for {name, _} <- c.ends,
                match?({:exit, {:"$erpc_reply", _}}, ended(name, s)),
                do: name

          claim(c.claim, c, s, Map.drop(ends, answered))
      end

    {level, more} = if is_tuple(level), do: level, else: {level, 0}
    kept = s.kept + more

    if kept > 0 do
      IO.puts(
        "#{if kept == 1, do: "1 message was", else: "#{kept} messages were"} kept by the script and delayed: the program sent #{if kept == 1, do: "it", else: "them"}, and before it arrived the receiver looked into its mailbox, or got something else, or the trace ended and the property looked there. Erlang guarantees the order of the signals of one process to another and no more, so it allows this delay (none was overtaken by a later signal of its sender)"
      )

      IO.puts(
        "So this is a run that is allowed, and not one that the BEAM has made by itself. A current OTP may show it rarely or never on one node: a message is in the queue of its receiver when the send returns, and only a receiver with message_queue_data: :off_heap has been seen to get the messages of two senders in another order"
      )
    end

    if level == "NOT REPRODUCED" do
      IO.puts(level)
      1
    else
      IO.puts(if kept > 0, do: level <> " WITH DELAYED MESSAGES", else: level)
      0
    end
  end

  # The property itself, where the script can ask the nodes for it. (The
  # others are not confirmed by a run that matches: OUTCOME MATCHED.)
  #
  # A signal that is on its way at the end of the trace (`pending`) is not in
  # the view's `messages`. On a real node it is there, unless the script keeps
  # it: if the function has another answer then, the violation is one of a
  # moment that only a delay of that signal gives.
  defp claim({:law, law}, c, s, _ends) do
    pending = Map.get(c, :pending, [])

    cond do
      not law(law, c, s) ->
        "NOT REPRODUCED"

      pending == [] or law(law, c, s, true) ->
        # (what is kept for this question alone makes no difference: no delay)
        {"REPRODUCED", -Enum.count(pending, & &1.quiet)}

      late = Enum.find(pending, &(not &1.kept)) ->
        cannot(
          s,
          "#{late.what} (step #{late.step}) is still on its way when the trace ends, and the property is violated only as long as nothing that is on its way is in a mailbox. On a real node it is in the mailbox of #{late.to}; the script cannot keep it"
        )

      true ->
        "REPRODUCED"
    end
  end

  defp claim(:stuck, c, _s, _ends) do
    # (stuck/2 has looked, or the script has ended there)
    IO.puts("Deadlock: every process was let go, and none went on in #{c.wait} ms")
    "REPRODUCED"
  end

  defp claim(:crash, c, s, ends) do
    expected = for {name, reason} <- c.expect_exit, do: {name, norm(reason, s)}

    crashed =
      for {name, {{:exit, reason}, _}} <- ends,
          not match?({:dead, :"$nodedown"}, s.gone[name]),
          not normal?(reason),
          {name, reason} not in expected,
          do: name

    case Enum.sort(crashed) do
      [] ->
        IO.puts("NoCrash holds for what the nodes have: no process has ended with a crash")
        "NOT REPRODUCED"

      names ->
        IO.puts("NoCrash is false for what the nodes have: a crash of #{Enum.join(names, ", ")}")
        "REPRODUCED"
    end
  end

  defp claim({:not_asked, why}, _c, _s, _ends) do
    IO.puts(why)
    "OUTCOME MATCHED"
  end

  # (how a process ends on purpose, as NoCrash of the model has it)
  defp normal?(reason), do: reason in [:normal, :shutdown] or match?({:shutdown, _}, reason)

  # As in the model (GlaResultOf): a client of keep_alive that has
  # returned lives on, and a signal that ends it later is how it ended.
  # What it had returned counts when its node stops.
  defp ended(name, s) do
    returned = is_map_key(s.results, name) and not is_map_key(s.begun, name)

    cond do
      s.pids[name] == nil ->
        :not_started

      returned and not (name in s.c.keep_alive and killed?(info(s, name))) ->
        {:ok, s.results[name]}

      true ->
        case info(s, name) do
          {:dead, reason} -> {:exit, reason}
          {:alive, _} when is_map_key(s.states, name) -> {:alive, {:state, s.states[name]}}
          {:alive, _} -> {:alive, :waiting}
        end
    end
  end

  defp killed?({:dead, :"$nodedown"}), do: false
  defp killed?({:dead, _}), do: true
  defp killed?(_), do: false

  # a trace that ends with processes that wait for ever: everybody may run
  # now, and nobody does
  defp stuck(c, s) do
    for {node, _} <- s.peers, do: ask(s, node, :release)
    # (an exchange of names that OTP would still make takes it up to three
    # seconds to begin)
    Process.sleep(if c.shared, do: max(c.wait, 5000), else: c.wait)

    for {node, _} <- s.peers do
      if ask(s, node, :moved), do: cannot(s, "a process of #{node} goes on")
    end
  end

  # The law of the scenario, asked of what the nodes have.
  # `all?`: with the signals that are on their way in the trace, and says
  # nothing.
  defp law({m, f, args}, c, s, all? \\ false) do
    info = for name <- Map.keys(s.pids), into: %{}, do: {name, info(s, name)}
    all = Keyword.keys(c.servers) ++ Keyword.keys(c.clients)
    alive = fn name -> match?({:alive, _}, info[name]) end
    short = fn term -> nodes(term, s) end

    view = %{
      state: Map.new(Keyword.keys(c.servers), &{&1, short.(s.states[&1])}),
      result:
        Map.new(all, fn name ->
          value =
            case ended(name, s) do
              {:ok, v} -> {:ok, v}
              {:exit, r} -> {:exit, r}
              _ -> :running
            end

          {name, short.(value)}
        end),
      alive: Map.new(all, &{&1, alive.(&1)}),
      messages:
        Map.new(all, fn name ->
          list = if alive.(name), do: elem(info[name], 1).messages, else: []

          # (a server may have been given its next message already)
          list =
            case s.at[name] do
              {:enter, :handle_event, [{:call, from}, m | _]} -> [{:"$gen_call", from, m} | list]
              {:enter, :handle_event, [:cast, m | _]} -> [{:"$gen_cast", m} | list]
              {:enter, :handle_event, [:info, m | _]} -> [m | list]
              {:enter, :handle_info, [m | _]} -> [m | list]
              {:enter, :handle_cast, [m | _]} -> [{:"$gen_cast", m} | list]
              {:enter, :handle_call, [m, from | _]} -> [{:"$gen_call", from, m} | list]
              _ -> list
            end

          pending = for p <- Map.get(c, :pending, []), p.to == name, do: p

          list =
            if all?,
              do: list ++ for(%{kept: true} = p <- pending, do: held(p, s)),
              else: Enum.reduce(Enum.reverse(pending), list, &without(&1, &2, s))

          {name,
           Enum.map(list, fn
             {:"$gen_cast", r} -> {:cast, short.(r)}
             {:"$gen_call", _, r} -> {:call, short.(r)}
             m -> short.(m)
           end)}
        end),
      pids: Map.new(all, &{&1, s.pids[&1]}),
      started: for(name <- c.started, pid = s.pids[name], do: {pid, alive.(name)}),
      finished: c.finished,
      connected: c.connected,
      links: Enum.map(c.end_links, &List.to_tuple/1),
      down: Enum.sort(Map.keys(s.real) -- Map.keys(s.peers)),
      # (for Laws.membership_consistent/4, which is false only where the
      # model has all settled)
      gla_settled: true
    }

    # (a law is given the nodes by their names in the scenario)
    # (two laws of one function have one name: which one this is)
    given = if args == [], do: "", else: "; it was given #{inspect(args)}"
    name = "#{inspect(m)}.#{f}/#{1 + length(args)}"

    all = [view | args |> args(s) |> nodes(s)]

    if all?, do: violated?(m, f, all), else: said(apply(m, f, all), name, given)
  end

  defp violated?(m, f, args) do
    apply(m, f, args) == false
  catch
    _, _ -> false
  end

  defp said(answer, name, given) do
    case answer do
      false ->
        IO.puts("#{name} is false for what the nodes have#{given}")
        true

      other ->
        IO.puts("#{name} is #{inspect(other)} for what the nodes have#{given}")
        false
    end
  end

  # the message of a step that the script keeps to the end
  defp held(%{step: n, from: p}, s) do
    ask(s, s.where[p], {:held, s.held[n]})
  end

  # The mailbox without a signal that is on its way in the trace: the last such
  # message, for the process does not look any more after it has come.
  defp without(%{kept: true}, list, _s), do: list

  defp without(%{message: like, from: p}, list, s) do
    same? = fn message ->
      case {like, message} do
        {:down, {_, ref, :process, pid, _}} when is_reference(ref) and is_pid(pid) ->
          s.names[pid] == p

        {:down, {_, ref, :process, {name, _}, _}} when is_reference(ref) and is_atom(name) ->
          true

        {kind, {:EXIT, pid, _}} when kind in [:exit, :farexit, :link] ->
          s.names[pid] == p

        _ ->
          norm(message, s) == like
      end
    end

    case Enum.find_index(Enum.reverse(list), same?) do
      nil -> list
      i -> List.delete_at(list, length(list) - 1 - i)
    end
  end

  # (as norm/2, but for the processes: a law compares them)
  defp nodes(term, s) do
    case term do
      a when is_atom(a) -> Map.get(s.short, a, a)
      [h | t] -> [nodes(h, s) | nodes(t, s)]
      t when is_tuple(t) -> t |> Tuple.to_list() |> nodes(s) |> List.to_tuple()
      %{} = m -> Map.new(:maps.to_list(m), fn {k, v} -> {nodes(k, s), nodes(v, s)} end)
      other -> other
    end
  end
end
