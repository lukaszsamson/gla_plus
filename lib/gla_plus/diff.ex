defmodule GlaPlus.Diff do
  @moduledoc false

  alias GlaPlus.{Check, Loader, RunDir, Scenario}
  alias GlaPlus.TLC.Value

  defmodule Observation do
    @moduledoc false
    def results(view), do: view.result
  end

  # Load the scenario once in an unnamed peer. Each trial gets a fresh
  # VM or group of VMs and the very same compiled files.
  def run(path, trials, timeout, mode \\ :returns) do
    with {:ok, s, beams, ends} <- peer(&model(&1, path, mode)) do
      sample(s, beams, ends, trials, timeout, mode)
    end
  end

  defp model(peer, path, mode) do
    with {:ok, s, beams} <- call(peer, :prepare, [path, mode], 30_000),
         # One check, possibly another search to collect observations.
         limit = min(4_294_967_295, (s.translate_timeout + 2 * s.timeout + 30) * 1000),
         {:ok, ends} <- call(peer, :collect, [s, mode], limit) do
      {:ok, s, beams, ends}
    end
  end

  # One exhaustive search for a disjoint choice of deterministic calls.
  # Each call still gets its own fresh BEAM with the same compiled code.
  def run_cases(s, ids, timeout) do
    with {:ok, s, beams, ends} <-
           peer(&model(&1, s, if(length(ids) == 1, do: :single_probe, else: :options))) do
      %{clients: [client: {mod, :run, []}]} = s
      compare_cases(s, mod, ids, beams, ends, timeout)
    end
  end

  # Only an isolated deterministic probe has this contract. A scenario
  # can have both a failing schedule and a normal return on the BEAM.
  defp compare_cases(s, mod, [id], beams, {:counterexample, _} = failure, timeout) do
    trial = %{s | clients: [client: {mod, :probe, [id]}]}

    with {:ok, %{client: value}} <- peer(&call(&1, :trial, [trial, beams, 1, :returns], timeout)) do
      {:ok, [{:different, value, failure}]}
    end
  end

  defp compare_cases(s, mod, ids, beams, ends, timeout) do
    groups = Enum.group_by(ends, fn %{client: {id, _}} -> id end, fn %{client: {_, v}} -> v end)

    # A complete search that lost a branch is a difference. Rechecking
    # the branch alone could hide exactly that failure.
    case Map.keys(groups) -- ids do
      [] ->
        results =
          for id <- ids do
            trial = %{s | clients: [client: {mod, :probe, [id]}]}
            values = Map.get(groups, id, [])

            case peer(&call(&1, :trial, [trial, beams, 1, :returns], timeout)) do
              {:ok, %{client: value}} when values === [value] -> :same
              {:ok, %{client: value}} -> {:different, value, Enum.sort(values)}
              {:incomplete, _} = failure -> failure
            end
          end

        {:ok, results}

      extra ->
        {:unexpected, Enum.sort(extra)}
    end
  end

  defp sample(s, beams, ends, trials, timeout, mode) do
    Enum.reduce_while(1..trials, MapSet.new(), fn i, seen ->
      case sample_once(s, beams, i, timeout, mode) do
        {:ok, outcome} ->
          if MapSet.member?(ends, outcome) do
            {:cont, MapSet.put(seen, outcome)}
          else
            {:halt, {:missing, i, outcome, ends}}
          end

        {:incomplete, why} ->
          {:halt, {:incomplete, "trial #{i}: #{why}"}}
      end
    end)
    |> case do
      %MapSet{} = seen -> {:sampled, MapSet.size(seen), MapSet.difference(ends, seen)}
      other -> other
    end
  end

  defp sample_once(%{nodes: []} = s, beams, index, timeout, mode),
    do: peer(&call(&1, :trial, [s, beams, index, mode], timeout))

  defp sample_once(s, beams, index, timeout, mode),
    do: GlaPlus.Diff.Nodes.run(s, beams, index, timeout, mode)

  @doc false
  def peer(fun, boot_timeout \\ 30_000, app_timeout \\ 15_000) do
    with {:ok, peer, _} <- start_peer(boot_timeout) do
      try do
        with {:ok, _} <- call(peer, :application, :ensure_all_started, [:elixir], app_timeout) do
          fun.(peer)
        end
      after
        :peer.stop(peer)
      end
    end
  end

  defp start_peer(timeout) do
    paths = Enum.flat_map(Enum.reverse(:code.get_path()), &[~c"-pa", &1])

    :peer.start(%{
      connection: :standard_io,
      args: [~c"+S", ~c"2:2" | paths],
      wait_boot: timeout,
      shutdown: :close
    })
  catch
    :exit, :timeout -> {:incomplete, "peer timed out after #{timeout} ms (boot)"}
  end

  defp call(peer, fun, args, timeout), do: call(peer, __MODULE__, fun, args, timeout)

  defp call(peer, module, fun, args, timeout) do
    :peer.call(peer, module, fun, args, timeout)
  catch
    :exit, {:timeout, _} -> {:incomplete, "peer timed out after #{timeout} ms (#{fun})"}
  end

  @doc false
  def prepare(path, mode \\ :returns) do
    s = if is_struct(path, Scenario), do: path, else: Scenario.load(path)

    cond do
      s.nodes != [] and s.restart != [] ->
        {:incomplete, "cannot compare node restarts"}

      s.nodes != [] and (s.servers != [] or s.statems != []) ->
        {:incomplete, "distributed trials require a clients-only scenario"}

      s.nodes != [] and mode not in [:returns, :exits] ->
        {:incomplete, "--#{mode} is only supported on one node"}

      s.clients == [] ->
        {:incomplete, "no clients to observe"}

      map_size(s.stubs) > 0 or s.ebin != [] ->
        {:incomplete, "cannot compare stubs or replacement ebin paths"}

      s.app_env != [] ->
        {:incomplete, "cannot compare a scenario with app_env:"}

      map_size(s.timer_budgets) > 0 ->
        {:incomplete, "BEAM trials cannot enforce timer_budgets:"}

      later_registration?(s) ->
        {:incomplete, "a later server is registered after an earlier init/1 in BEAM trials"}

      s.allow_crash or s.skip_generic != [] ->
        {:incomplete, "requires all generic safety checks"}

      mode in [:mailboxes, :resources] and (s.servers != [] or s.statems != []) ->
        {:incomplete, "--#{mode} requires a scenario with only clients"}

      mode in [:mailboxes, :resources] and Keyword.keys(s.clients) -- s.keep_alive != [] ->
        {:incomplete, "--#{mode} requires every client in keep_alive"}

      mode != :exits and s.expect_exit != [] ->
        {:incomplete, "requires normal returns (use --exits with expect_exit)"}

      mode == :exits and s.keep_alive != [] ->
        {:incomplete, "--exits cannot observe a keep_alive client after it returns"}

      s.search != :exhaustive ->
        {:incomplete, "requires search: :exhaustive"}

      true ->
        {:ok, s, Loader.compile_files(s.files)}
    end
  end

  # All client names and the first server name exist before its init/1.
  # The model also installs every later server name up front.
  defp later_registration?(s) do
    (s.servers ++ s.statems)
    |> Enum.drop(1)
    |> Enum.any?(fn {name, _} -> name in s.registered end)
  end

  # Measure the set of joint outcomes, even if a property of the original
  # scenario would have stopped the check at the first violating state.
  @doc false
  def collect(s, mode \\ :returns) do
    projected = %{
      s
      | name: "diff_#{s.name}",
        observe: {Observation, :results},
        checks: [],
        props: nil,
        invariants: [],
        properties: [],
        finally: [],
        cover: [],
        cover_finally: [],
        eventually: [],
        leads_to: [],
        refines: []
    }

    projected =
      if mode in [:mailboxes, :resources] do
        {file, extra} =
          if mode == :mailboxes,
            do: {"GlaDiffMailboxes", []},
            else: {"GlaDiffResources", ["GlaDiffDirectMonitors"]}

        %{
          projected
          | observe: true,
            props: Path.join(RunDir.priv(), "diff/#{file}.tla"),
            invariants: ~w(GlaDiffNoWorkers GlaDiffNoTimers GlaDiffNoExits) ++ extra
        }
      else
        projected
      end

    elixir = mode not in [:mailboxes, :resources]

    case Check.run(projected) do
      %{kind: :pass, exhaustive: true, terminals: [_ | _] = ends, elixir_terminals: ^elixir} ->
        clients = Keyword.keys(s.clients)

        projection =
          cond do
            mode == :resources -> {:resources, clients}
            mode == :returns and s.nodes != [] -> :distributed_returns
            true -> mode
          end

        outcomes =
          for results <- ends, into: MapSet.new() do
            for name <- clients, into: %{} do
              {name, model_outcome(results, name, projection)}
            end
          end

        {:ok, outcomes}

      %{kind: :counterexample, property: property}
      when mode == :single_probe and property in ["NoCrash", "Deadlock", "NoWaitCycle"] ->
        {:ok, {:counterexample, property}}

      %{kind: :unsupported, reason: why} when mode in [:options, :single_probe] ->
        {:incomplete, "UNSUPPORTED  #{why}"}

      result ->
        {:incomplete, "no exhaustive set of client outcomes\n" <> Check.format(result)}
    end
  catch
    {:incomplete, _} = failure -> failure
  end

  defp model_outcome(results, name, {:resources, clients}) do
    [value, tables, edges] = Value.get(results, {:mv, Atom.to_string(name)})

    entries =
      for q <- clients do
        [linked, count] = Value.get(edges, {:mv, Atom.to_string(q)})
        {q, linked, count}
      end

    # Client names come from the scenario. Even :function is an ordinary
    # name here. Only the return can contain an encoded model value.
    %{
      return: outcome(name, {:ok, Value.to_elixir(value)}, :resources, :model),
      tables: tables,
      links: Enum.sort(for {q, true, _} <- entries, do: q),
      monitors: for({q, _, n} <- entries, n > 0, into: %{}, do: {q, n})
    }
  end

  defp model_outcome(results, name, :mailboxes) do
    [value, messages] = Value.get(results, {:mv, Atom.to_string(name)})
    observ = %{return: Value.to_elixir(value), messages: Enum.map(messages, &Value.to_elixir/1)}
    outcome(name, {:ok, observ}, :mailboxes, :model)
  end

  defp model_outcome(results, name, mode),
    do: outcome(name, Map.fetch!(results, name), mode, :model)

  @doc false
  def trial(s, beams, index, mode \\ :returns, ready \\ &Function.identity/1) do
    for {m, bin} <- beams, do: {:module, ^m} = :code.load_binary(m, ~c"gla.diff", bin)
    ref = make_ref()
    parent = self()

    clients =
      for {name, mfa} <- s.clients do
        stay = name in s.keep_alive
        {pid, mon} = spawn_monitor(fn -> client(parent, ref, mfa, stay) end)
        if name in s.registered, do: Process.register(pid, name)
        {name, pid, mon}
      end

    pids = ready.(Map.new(clients, fn {name, pid, _} -> {name, pid} end))
    pids = start_servers(s.servers, GenServer, s.registered, pids)
    pids = start_servers(s.statems, :gen_statem, s.registered, pids)

    # Rotate the release order. The BEAM schedules the calls themselves.
    {first, last} = Enum.split(clients, rem(index - 1, length(clients)))
    for {_, pid, _} <- last ++ first, do: send(pid, {ref, pids})

    results =
      for {name, pid, mon} <- clients, into: %{} do
        result =
          receive do
            {^ref, ^pid, value} ->
              if mode == :exits, do: await_normal_exit(name, pid, mon)
              {:ok, value}

            {:DOWN, ^mon, :process, ^pid, reason} ->
              {:exit, reason}
          end

        {name, outcome(name, result, mode, :beam)}
      end

    if mode in [:mailboxes, :resources] do
      {:ok, snapshot(clients, ref, results, mode)}
    else
      {:ok, results}
    end
  catch
    {:incomplete, _} = failure -> failure
  end

  # Wait for every return before sending any control messages. Each
  # client waits for a marker from each sender, so even delayed messages
  # precede that sender's marker. Nothing depends on a quiet period.
  defp snapshot(clients, ref, results, mode) do
    senders = Enum.map(clients, &elem(&1, 1))
    for pid <- senders, do: send(pid, {ref, :snapshot, senders, mode})

    # A missing sender can leave every other client waiting for its
    # marker. Watch all the monitors while collecting each snapshot.
    monitors = Map.new(clients, fn {name, _, mon} -> {mon, name} end)

    messages =
      for {name, pid, _} <- clients, into: %{} do
        receive do
          {^ref, ^pid, :messages, messages} ->
            {name, messages}

          {:DOWN, mon, :process, _, _} when is_map_key(monitors, mon) ->
            what = if mode == :mailboxes, do: "mailbox", else: "resource"
            throw({:incomplete, "#{monitors[mon]} died before the #{what} snapshot"})
        end
      end

    if mode == :resources do
      resources(clients, results)
    else
      for {name, pending} <- messages, into: %{} do
        obs = %{return: Map.fetch!(results, name), messages: pending}
        {name, outcome(name, {:ok, obs}, :mailboxes, :beam)}
      end
    end
  end

  # Wait for the last marker before reading any client. A later client
  # can still be processing an earlier link or unlink from another one.
  defp resources(clients, results) do
    names = Map.new(clients, fn {name, pid, _} -> {pid, name} end)

    lookup = fn pid ->
      case Map.fetch(names, pid) do
        {:ok, name} -> name
        :error -> throw({:incomplete, "resource target is not a client pid"})
      end
    end

    tables = Enum.frequencies_by(:ets.all(), &:ets.info(&1, :owner))

    for {name, pid, _} <- clients, into: %{} do
      info =
        Process.info(pid, [:links, :monitors]) ||
          throw({:incomplete, "#{name} died during the resource snapshot"})

      monitors =
        Enum.frequencies_by(info[:monitors], fn
          {:process, target} when is_pid(target) -> lookup.(target)
          _ -> throw({:incomplete, "only direct process monitors can be compared"})
        end)

      {name,
       %{
         return: Map.fetch!(results, name),
         tables: Map.get(tables, pid, 0),
         links: info[:links] |> Enum.map(lookup) |> Enum.sort(),
         monitors: monitors
       }}
    end
  end

  # The model commits the return and normal termination together. A
  # signal could kill the real client just after it sent its result.
  defp await_normal_exit(name, pid, mon) do
    receive do
      {:DOWN, ^mon, :process, ^pid, :normal} -> :ok
      {:DOWN, ^mon, :process, ^pid, _} -> throw({:incomplete, "#{name} died after returning"})
    end
  end

  # Keep the original return-only comparison for scenarios without --exits.
  defp outcome(_, {:ok, value}, :returns, :model), do: value

  defp outcome(name, {:exit, reason}, mode, _) when mode != :exits,
    do: throw({:incomplete, "#{name} exited: #{inspect(reason)}"})

  # The model uses [] for an exception's stacktrace. Neither truncating
  # the real reason nor interpreting an explicit exit({reason, []}) as
  # an exception gives an exact comparison.
  defp outcome(name, {:exit, {_, stack}}, :exits, source) when is_list(stack),
    do: throw({:incomplete, "#{source}: #{name} has a stacktrace-shaped exit reason"})

  defp outcome(name, {tag, value} = result, mode, source) when tag in [:ok, :exit] do
    unless portable?(value, source) do
      why =
        case source do
          :model -> "model: #{name} has a possible pid, reference or function in its outcome"
          :beam -> "#{name} has a pid, port, function or reference in its outcome"
        end

      throw({:incomplete, why})
    end

    if mode == :exits, do: result, else: value
  end

  # Model pids, references (including table ids) and functions decode
  # to plain data. Reject ambiguous encodings even in unsampled results.
  defp portable?({:pid, id}, :model) when is_binary(id), do: false
  defp portable?({tag, id, _}, :model) when tag in [:ref, :ets] and is_binary(id), do: false
  defp portable?(:function, :model), do: false
  defp portable?([h | t], src), do: portable?(h, src) and portable?(t, src)
  defp portable?(t, src) when is_tuple(t), do: portable?(Tuple.to_list(t), src)

  defp portable?(t, src) when is_map(t),
    do: portable?(:maps.keys(t), src) and portable?(:maps.values(t), src)

  defp portable?(t, _), do: not (is_pid(t) or is_port(t) or is_function(t) or is_reference(t))

  defp start_servers(servers, kind, registered, pids) do
    Enum.reduce(servers, pids, fn {name, {mod, arg}}, acc ->
      arg = resolve(arg, acc)

      start =
        case {kind, name in registered} do
          {GenServer, true} -> GenServer.start(mod, arg, name: name)
          {:gen_statem, true} -> :gen_statem.start({:local, name}, mod, arg, [])
          _ -> kind.start(mod, arg, [])
        end

      case start do
        {:ok, pid} -> Map.put(acc, name, pid)
        other -> throw({:incomplete, "starting #{name} returned #{inspect(other)}"})
      end
    end)
  end

  defp client(parent, ref, {mod, fun, args}, stay) do
    receive do
      {^ref, pids} ->
        value = apply(mod, fun, resolve(args, pids))
        send(parent, {ref, self(), value})
        if stay, do: park(parent, ref)
    end
  end

  defp park(parent, ref) do
    receive do
      {^ref, :snapshot, senders, mode} ->
        for pid <- senders, do: send(pid, {ref, :marker, self()})
        for pid <- senders, do: receive(do: ({^ref, :marker, ^pid} -> :ok))
        messages = if mode == :mailboxes, do: drain([]), else: []
        send(parent, {ref, self(), :messages, messages})
        park(parent, ref)

      {^ref, :stop} ->
        :ok
    end
  end

  defp drain(acc) do
    receive do
      message -> drain([message | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp resolve({:pid, name}, pids) when is_atom(name) do
    case Map.fetch(pids, name) do
      {:ok, pid} -> pid
      :error -> throw({:incomplete, "argument names a process not started yet: #{inspect(name)}"})
    end
  end

  defp resolve(t, _) when is_tuple(t) and tuple_size(t) > 0 and elem(t, 0) == :pid, do: t
  defp resolve(t, pids) when is_tuple(t), do: List.to_tuple(resolve(Tuple.to_list(t), pids))
  defp resolve([head | tail], pids), do: [resolve(head, pids) | resolve(tail, pids)]
  defp resolve(m, pids) when is_map(m), do: Map.new(resolve(:maps.to_list(m), pids))
  defp resolve(t, _), do: t
end
