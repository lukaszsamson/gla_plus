defmodule GlaPlus.Diff do
  @moduledoc false

  alias GlaPlus.{Check, Loader, Scenario}

  defmodule Observation do
    @moduledoc false
    def results(view), do: view.result
  end

  # No distribution, even for the check. Load the scenario just once and
  # run its compiled files unchanged in a fresh VM for each trial.
  def run(path, trials, timeout) do
    with {:ok, s, beams, ends} <- peer(&model(&1, path)) do
      sample(s, beams, ends, trials, timeout)
    end
  end

  defp model(peer, path) do
    with {:ok, s, beams} <- call(peer, :prepare, [path], 30_000),
         # One check, possibly another search to collect observations.
         limit = min(4_294_967_295, (s.translate_timeout + 2 * s.timeout + 30) * 1000),
         {:ok, ends} <- call(peer, :collect, [s], limit) do
      {:ok, s, beams, ends}
    end
  end

  defp sample(s, beams, ends, trials, timeout) do
    Enum.reduce_while(1..trials, MapSet.new(), fn i, seen ->
      case peer(&call(&1, :trial, [s, beams, i], timeout)) do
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

  defp peer(fun) do
    paths = Enum.flat_map(Enum.reverse(:code.get_path()), &[~c"-pa", &1])

    {:ok, peer, _} =
      :peer.start(%{
        connection: :standard_io,
        args: [~c"+S", ~c"2:2" | paths],
        wait_boot: 30_000,
        shutdown: :close
      })

    try do
      {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir], 15_000)

      fun.(peer)
    after
      :peer.stop(peer)
    end
  end

  defp call(peer, fun, args, timeout) do
    :peer.call(peer, __MODULE__, fun, args, timeout)
  catch
    :exit, {:timeout, _} -> {:incomplete, "peer timed out after #{timeout} ms (#{fun})"}
  end

  @doc false
  def prepare(path) do
    s = Scenario.load(path)

    cond do
      s.nodes != [] ->
        {:incomplete, "only one node is supported"}

      s.clients == [] ->
        {:incomplete, "no clients to observe"}

      map_size(s.stubs) > 0 or s.ebin != [] ->
        {:incomplete, "cannot compare stubs or replacement ebin paths"}

      s.allow_crash or s.expect_exit != [] or s.skip_generic != [] ->
        {:incomplete, "requires normal returns and all generic safety checks"}

      s.search != :exhaustive ->
        {:incomplete, "requires search: :exhaustive"}

      true ->
        {:ok, s, Enum.flat_map(s.files, &Loader.compile_file/1)}
    end
  end

  # Measure the set of joint returns, even if a property of the original
  # scenario would have stopped the check at the first violating state.
  @doc false
  def collect(s) do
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

    case Check.run(projected) do
      %{kind: :pass, exhaustive: true, terminals: [_ | _] = ends, elixir_terminals: true} ->
        clients = Keyword.keys(s.clients)

        outcomes =
          for results <- ends, into: MapSet.new() do
            for name <- clients, into: %{} do
              {:ok, value} = Map.fetch!(results, name)
              {name, value}
            end
          end

        {:ok, outcomes}

      result ->
        {:incomplete, "no exhaustive set of client returns\n" <> Check.format(result)}
    end
  end

  @doc false
  def trial(s, beams, index) do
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

    pids = Map.new(clients, fn {name, pid, _} -> {name, pid} end)
    pids = start_servers(s.servers, GenServer, s.registered, pids)
    pids = start_servers(s.statems, :gen_statem, s.registered, pids)

    # Rotate the release order. The BEAM schedules the calls themselves.
    {first, last} = Enum.split(clients, rem(index - 1, length(clients)))
    for {_, pid, _} <- last ++ first, do: send(pid, {ref, pids})

    results =
      for {name, pid, mon} <- clients, into: %{} do
        receive do
          {^ref, ^pid, result} ->
            if portable?(result),
              do: {name, result},
              else: throw({:incomplete, "#{name} returned a pid, port, function or reference"})

          {:DOWN, ^mon, :process, ^pid, reason} ->
            throw({:incomplete, "#{name} exited: #{inspect(reason)}"})
        end
      end

    {:ok, results}
  catch
    {:incomplete, _} = failure -> failure
  end

  # There is no cross-VM identity for these values. In particular a
  # model reference is decoded as a tagged tuple.
  defp portable?([h | t]), do: portable?(h) and portable?(t)
  defp portable?(t) when is_tuple(t), do: portable?(Tuple.to_list(t))
  defp portable?(t) when is_map(t), do: portable?(:maps.to_list(t))
  defp portable?(t), do: not (is_pid(t) or is_port(t) or is_function(t) or is_reference(t))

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
        if stay, do: receive(do: ({^ref, :stop} -> :ok))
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
