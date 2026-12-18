# Highlander on two nodes: a partition that heals, and the end of the
# Highlander that owns the child.
#
#   elixir two_nodes.exs                                  (Highlander main from GitHub)
#   HIGHLANDER_PATH=~/highlander elixir two_nodes.exs     (a local checkout)
#   RUNS=10 elixir two_nodes.exs                          (runs of each case, default 5)
#
# Two real nodes (:peer). On each, as in the README, a supervisor with
# one child `{Highlander, {Repro.Child, ...}}`. Repro.Child is a
# GenServer that traps exits; its terminate/2 can take some time, and it
# can be started with `name: {:global, :repro_child}`.
#
# Printed for each case: what is alive on {left, right} some seconds
# after the last event, and the reasons with which Highlander processes
# ended.
#
# Output with Highlander main (e35ad71, 0.2.1), OTP 28, Elixir
# 1.21.0-rc.0, shortened ({left, right}; the left node starts first and
# owns the child; every case gave the same in 5 of 5 runs, except which
# node has the child at the end of 5):
#
#   1. partition and heal, the child has no name
#     children: {0, 1}   highlander: {true, true}
#     ended on the left:  [highlander: {:shutdown, :name_conflict}]
#   2. partition and heal, the child is named {:global, _}
#     children: {0, 1}   highlander: {true, true}
#   3. as 2, the child's terminate/2 takes 300 ms
#     children: {1, 0}   highlander: {true, false}   top_supervisor: {true, false}
#     ended on the left:  [highlander: {:shutdown, :name_conflict}]
#     ended on the right: [highlander: :noproc, top_supervisor: :shutdown]
#   4. as 3, the Highlander is restart: :temporary
#     children: {0, 0}   highlander: {false, false}   top_supervisor: {true, true}
#     ended on the right: [highlander: :noproc]
#   5. the owning Highlander is killed, the child has no name, terminate/2 takes 300 ms
#     children: {1, 0} or {0, 1}   most_children_at_once: 2
#   6. as 5, the child is named {:global, _}
#     children: {0, 0}   highlander: {false, false}   top_supervisor: {false, false}
#     ended on the left:  [highlander: :killed, top_supervisor: :shutdown]
#     ended on the right: [highlander: {:badmatch, {:failed_to_start_child, :already_started}},
#                          top_supervisor: :shutdown]
#
# (`ended` lists what the watching process saw; a Highlander that is
# restarted and ends within a few milliseconds can be missing from it.
# `:noproc` is the exit of terminate/2, `Supervisor.stop/2` of a
# supervisor that has stopped; it follows a FunctionClauseError in
# handle_info/2 for `{:EXIT, supervisor, :shutdown}`, visible with the
# Logger.configure line removed.)

deps =
  case System.get_env("HIGHLANDER_PATH") do
    nil -> [{:highlander, github: "derekkraan/highlander"}]
    path -> [{:highlander, path: Path.expand(path)}]
  end

Mix.install(deps)

defmodule Repro do
  @on_peer ~S"""
  defmodule Repro.Child do
    use GenServer

    def start_link({named, stop_ms}) do
      opts = if named, do: [name: {:global, :repro_child}], else: []
      GenServer.start_link(__MODULE__, stop_ms, opts)
    end

    def init(stop_ms) do
      Process.flag(:trap_exit, true)
      {:ok, stop_ms}
    end

    def terminate(_reason, stop_ms), do: Process.sleep(stop_ms)
  end

  defmodule Repro.Node do
    # The README's supervisor, registered as Repro.Top, under a process
    # that outlives the :peer.call; and a process that writes down the
    # reason of every Highlander that ends.
    def start(named, stop_ms, restart) do
      Logger.configure(level: :none)
      caller = self()

      spawn(fn ->
        :ets.new(:repro_exits, [:named_table, :public, :ordered_set])
        Process.flag(:trap_exit, true)
        hl = Supervisor.child_spec({Highlander, {Repro.Child, {named, stop_ms}}}, restart: restart)
        {:ok, _} = Supervisor.start_link([hl], strategy: :one_for_one, name: Repro.Top)
        send(caller, :started)
        watch(%{})
      end)

      receive do: (:started -> :ok)
    end

    defp watch(seen) do
      seen =
        case highlander() do
          pid when is_pid(pid) and not is_map_key(seen, pid) ->
            Map.put(seen, pid, Process.monitor(pid))

          _ ->
            seen
        end

      receive do
        {:DOWN, _, :process, _pid, reason} -> note({:highlander, short(reason)})
        {:EXIT, _pid, reason} -> note({:top_supervisor, short(reason)})
      after
        2 -> :ok
      end

      watch(seen)
    end

    defp note(what), do: :ets.insert(:repro_exits, {System.unique_integer([:monotonic]), what})

    defp short({%FunctionClauseError{function: f, arity: a}, _}), do: {:function_clause, f, a}
    defp short({{:badmatch, {:error, {:shutdown, {:failed_to_start_child, _, {tag, _}}}}}, _}), do: {:badmatch, {:failed_to_start_child, tag}}
    defp short({:noproc, _}), do: :noproc
    defp short(other), do: other

    def highlander do
      with pid when is_pid(pid) <- Process.whereis(Repro.Top),
           [{_, hl, _, _}] when is_pid(hl) <- Supervisor.which_children(pid) do
        hl
      else
        _ -> nil
      end
    catch
      :exit, _ -> nil
    end

    def children do
      for pid <- Process.list(),
          {:dictionary, dict} <- [Process.info(pid, :dictionary)],
          Keyword.get(dict, :"$initial_call") == {Repro.Child, :init, 1},
          do: pid
    end

    def status do
      %{
        children: length(children()),
        highlander: is_pid(highlander()),
        top_supervisor: is_pid(Process.whereis(Repro.Top)),
        ended: for({_, what} <- :ets.tab2list(:repro_exits), do: what)
      }
    end

    def kill_highlander, do: Process.exit(highlander(), :kill)
  end
  """

  # Who can connect to the nodes: they listen on this machine only
  # (127.0.0.1), and their cookie is drawn for this run and given to each
  # over its standard input, so that it is in no command line (which
  # other users of the machine can read).
  @local [~c"-kernel", ~c"inet_dist_use_interface", ~c"{127,0,0,1}"]

  def cookie do
    with nil <- :persistent_term.get(:repro_cookie, nil) do
      cookie = String.to_atom("repro_" <> Base.encode16(:crypto.strong_rand_bytes(16)))
      :persistent_term.put(:repro_cookie, cookie)
      cookie
    end
  end

  def peers do
    paths = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])
    id = System.unique_integer([:positive])

    for side <- [:left, :right] do
      {:ok, peer, node} =
        :peer.start(%{
          name: :"hl_#{side}#{id}",
          host: ~c"127.0.0.1",
          longnames: true,
          # (the script's own node is no third node of the cluster)
          connection: :standard_io,
          args: paths ++ @local,
          # (an epmd that this starts listens on this machine only, too)
          env: [{~c"ERL_EPMD_ADDRESS", ~c"127.0.0.1"}]
        })

      true = :peer.call(peer, :erlang, :set_cookie, [cookie()])
      {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
      {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:logger])
      {_, _} = :peer.call(peer, Code, :eval_string, [@on_peer])
      {peer, node}
    end
  end

  def on(peer, fun, args \\ []), do: :peer.call(peer, Repro.Node, fun, args)

  def wait(fun, tries \\ 400) do
    cond do
      fun.() -> :ok
      tries == 0 -> raise "timeout"
      true -> Process.sleep(25) && wait(fun, tries - 1)
    end
  end

  def connect(l, r, node_r) do
    true = :peer.call(l, Node, :connect, [node_r])
    :ok = :peer.call(l, :global, :sync, [])
    :ok = :peer.call(r, :global, :sync, [])
  end

  # the most children alive at one moment on the two nodes together
  def most_children(l, r, ms) do
    until = System.monotonic_time(:millisecond) + ms

    Stream.repeatedly(fn -> length(on(l, :children)) + length(on(r, :children)) end)
    |> Enum.reduce_while(0, fn n, most ->
      if System.monotonic_time(:millisecond) > until, do: {:halt, max(n, most)}, else: {:cont, max(n, most)}
    end)
  end

  def trial(event, named, stop_ms, restart) do
    [{l, _}, {r, node_r}] = started = peers()

    try do
      connect(l, r, node_r)
      :ok = on(l, :start, [named, stop_ms, restart])
      :ok = on(r, :start, [named, stop_ms, restart])
      %{children: 1, highlander: true} = on(l, :status)
      %{children: 0, highlander: true} = on(r, :status)

      most =
        case event do
          :partition_and_heal ->
            true = :peer.call(l, Node, :disconnect, [node_r])
            # each side has a child of its own now
            wait(fn -> length(on(l, :children)) == 1 and length(on(r, :children)) == 1 end)
            connect(l, r, node_r)
            Process.sleep(4_000)
            nil

          :kill_owner ->
            on(l, :kill_highlander)
            most_children(l, r, 4_000)
        end

      {a, b} = {on(l, :status), on(r, :status)}

      %{
        children: {a.children, b.children},
        highlander: {a.highlander, b.highlander},
        top_supervisor: {a.top_supervisor, b.top_supervisor},
        most_children_at_once: most,
        ended: {a.ended, b.ended}
      }
    after
      for {peer, _} <- started, do: :peer.stop(peer)
    end
  end
end

runs = String.to_integer(System.get_env("RUNS", "5"))
IO.puts("Highlander #{Application.spec(:highlander, :vsn)}, OTP #{System.otp_release()}, Elixir #{System.version()}")
IO.puts("{left, right} below; the left node starts first and owns the child\n")

cases = [
  {"1. partition and heal, the child has no name", :partition_and_heal, false, 0, :permanent},
  {"2. partition and heal, the child is named {:global, _}", :partition_and_heal, true, 0, :permanent},
  {"3. as 2, the child's terminate/2 takes 300 ms", :partition_and_heal, true, 300, :permanent},
  {"4. as 3, the Highlander is restart: :temporary", :partition_and_heal, true, 300, :temporary},
  {"5. the owning Highlander is killed, the child has no name, terminate/2 takes 300 ms", :kill_owner, false, 300, :permanent},
  {"6. as 5, the child is named {:global, _}", :kill_owner, true, 300, :permanent}
]

for {title, event, named, stop_ms, restart} <- cases do
  IO.puts(title)
  results = for _ <- 1..runs, do: Repro.trial(event, named, stop_ms, restart)
  first = hd(results)

  for key <- [:children, :highlander, :top_supervisor, :most_children_at_once], first[key] != nil do
    IO.puts("  #{String.pad_trailing("#{key}:", 24)} #{inspect(first[key])}")
  end

  {el, er} = first.ended
  IO.puts("  ended on the left:       #{inspect(el, limit: :infinity)}")
  IO.puts("  ended on the right:      #{inspect(er, limit: :infinity)}")

  summary = Enum.frequencies_by(results, &Map.take(&1, [:children, :highlander, :most_children_at_once]))
  IO.puts("  #{runs} runs:")
  for {s, n} <- Enum.sort_by(summary, &(-elem(&1, 1))), do: IO.puts("    #{n} x #{inspect(Map.to_list(s))}")
  IO.puts("")
end
