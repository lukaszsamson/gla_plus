# Children, clients and laws for the installed Elixir's own
# DynamicSupervisor. No upstream code is copied here.
defmodule DS.Sup do
  # {:to, pid, opts}: see DS.Stub
  def init({:to, _pid, opts}), do: DynamicSupervisor.init(opts)
  def init(opts), do: DynamicSupervisor.init(opts)
end

defmodule DS.Stub do
  # in place of DynamicSupervisor.report_error/5 (the log): the process named
  # in the supervisor's argument is told the kind and the reason
  def report(kind, reason, _pid, _child, %{args: {:to, to, _}}),
    do: send(to, {:report, kind, reason})
end

# children that are GenServers, for what their init/1 may do
defmodule DS.W do
  use GenServer

  def start_link(arg), do: GenServer.start_link(__MODULE__, arg)
  def init(:fine), do: {:ok, :fine}
  def init(:ignore), do: :ignore
  def init(:stop), do: {:stop, :nope}
  def init(:exit), do: exit(:boom)
  def init(:raise), do: raise(ArgumentError, "no")
end

defmodule DS.C do
  # -- the children: plain linked processes, fewer steps than a GenServer

  def child(kind), do: {:ok, spawn_link(__MODULE__, :work, [kind])}

  # The first start in a supervisor works, every later one (the restart)
  # fails. This runs in the supervisor.
  def once do
    if Process.get(:once) do
      {:error, :nope}
    else
      Process.put(:once, true)
      child(:told)
    end
  end

  def work(:idle), do: Process.sleep(:infinity)
  def work({:exit, reason}), do: exit(reason)
  def work(:told), do: receive(do: ({:end, reason} -> exit(reason)))

  # ignores every exit signal but :kill
  def work(:stubborn) do
    Process.flag(:trap_exit, true)
    Process.sleep(:infinity)
  end

  # needs 10 ms to end
  def work(:slow) do
    Process.flag(:trap_exit, true)

    receive do
      {:EXIT, _, _} ->
        Process.sleep(10)
        exit(:shutdown)
    end
  end

  # takes its link away and ends with :noproc when it is asked to stop
  def work(:unlinks) do
    Process.flag(:trap_exit, true)

    receive do
      {:EXIT, sup, _} ->
        Process.unlink(sup)
        exit(:noproc)
    end
  end

  # takes its link away and ends whenever it likes
  def work({:unlinks_now, sup}) do
    Process.unlink(sup)
    exit(:boom)
  end

  def spec(kind, opts \\ [])
  def spec(:once, opts), do: spec_of({__MODULE__, :once, []}, opts)
  def spec({:server, arg}, opts), do: spec_of({DS.W, :start_link, [arg]}, opts)
  def spec(kind, opts), do: spec_of({__MODULE__, :child, [kind]}, opts)

  defp spec_of(start, opts) do
    %{
      id: :w,
      start: start,
      restart: Keyword.get(opts, :restart, :permanent),
      shutdown: Keyword.get(opts, :shutdown, 5000)
    }
  end

  # the child has ended already when the monitor is asked for
  defp gone(pid) do
    ref = Process.monitor(pid)

    receive do
      {:DOWN, ^ref, _, _, :noproc} -> true
      {:DOWN, ^ref, _, _, _} -> false
    end
  end

  # -- the calls: a value without pids, or {:exited, reason}

  def start(sup, kind, opts \\ []) do
    case DynamicSupervisor.start_child(sup, spec(kind, opts)) do
      {:ok, _} -> :started
      other -> other
    end
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exited, reason}
  end

  def terminate(sup, pid) do
    DynamicSupervisor.terminate_child(sup, pid)
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exited, reason}
  end

  def stop(sup), do: DynamicSupervisor.stop(sup)
  def kill(pid), do: Process.exit(pid, :kill)

  defp which(sup) do
    for {:undefined, pid, :worker, [_]} <- DynamicSupervisor.which_children(sup), do: pid
  end

  defp start!(sup, kind, opts) do
    {:ok, pid} = DynamicSupervisor.start_child(sup, spec(kind, opts))
    pid
  end

  # the child has ended, and this process knows it
  defp finish(pid, reason) do
    ref = Process.monitor(pid)
    send(pid, {:end, reason})
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
  end

  # -- 1: starting against the end of the supervisor

  # a parent that starts the supervisor and a child, tells `other`, and ends
  def parent(other, reason) do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
    send(other, {:sup, sup})
    :started = start(sup, :idle)
    exit(reason)
  end

  def start_told(kind), do: receive(do: ({:sup, sup} -> start(sup, kind)))

  def start_and_stop(sup) do
    start(sup, :idle)
    DynamicSupervisor.stop(sup)
  catch
    :exit, _ -> :exited
  end

  def stop_two(sup) do
    :started = start(sup, :idle)
    :started = start(sup, :stubborn, shutdown: 10)
    DynamicSupervisor.stop(sup)
  end

  # two children, the first killed at the moment of the stop
  def start_for_stop(sup, stopper) do
    a = start!(sup, :idle, restart: :temporary)
    start!(sup, :unlinks, restart: :temporary)
    send(stopper, :go)
    Process.exit(a, :kill)
    :ok
  end

  def stop_on_go(sup), do: receive(do: (:go -> DynamicSupervisor.stop(sup)))

  # -- 2: max_children

  # a child is known to have ended, and another one is started
  def replace(sup, kind, opts) do
    pid = start!(sup, kind, opts)
    finish(pid, :boom)
    start(sup, :idle)
  end

  # the same for a child that ends by itself, known by a :noproc
  def replace_noproc(sup) do
    pid = start!(sup, {:exit, :normal}, restart: :temporary)
    if gone(pid), do: start(sup, :idle), else: :monitored_in_time
  end

  # a permanent child ends, and at once somebody asks for another one
  def end_and_start(sup) do
    receive do
      {:child, pid} ->
        send(pid, {:end, :boom})
        start(sup, :idle)
    end
  end

  def start_and_tell(sup, kind, opts, other) do
    send(other, {:child, start!(sup, kind, opts)})
    :ok
  end

  # -- 3: restarts

  # For each reason: is a child back after one that ended with it?
  def restarts(sup, restart) do
    for reason <- [:normal, :shutdown, {:shutdown, :x}, :boom] do
      pid = start!(sup, :told, restart: restart)
      finish(pid, reason)
      after_end(sup, pid)
    end
  end

  defp after_end(sup, pid) do
    case which(sup) do
      [] ->
        :gone

      # the supervisor does not know yet (see look_after_end)
      [^pid] ->
        Process.sleep(1)
        after_end(sup, pid)

      [new] ->
        :ok = DynamicSupervisor.terminate_child(sup, new)
        :back
    end
  end

  def crash_loop(sup) do
    a = start(sup, :stubborn, shutdown: :brutal_kill)
    {a, start(sup, {:exit, :boom})}
  end

  # n crashes of the one child, `ms` apart
  def crashes(sup, n, ms) do
    start!(sup, :told, [])
    crash_again(sup, n, ms)
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exited, reason}
  end

  defp crash_again(_sup, 0, _ms), do: :survived

  defp crash_again(sup, n, ms) do
    [pid] = which(sup)
    finish(pid, :boom)
    # (time for the supervisor to hear of it: see look_after_end)
    if n > 1, do: Process.sleep(ms)
    crash_again(sup, n - 1, ms)
  end

  # -- 4: terminate_child

  def start_and_terminate(sup, kind, opts, other) do
    pid = start!(sup, kind, opts)
    send(other, {:child, pid})
    terminate(sup, pid)
  end

  def end_child(reason), do: receive(do: ({:child, pid} -> send(pid, {:end, reason})))
  def terminate_told(sup), do: receive(do: ({:child, pid} -> terminate(sup, pid)))
  def nothing, do: receive(do: ({:child, _} -> :ok))

  def terminate_ended(sup, kind) do
    pid = start!(sup, kind, [])
    finish(pid, :boom)
    terminate(sup, pid)
  end

  # what the supervisor said of the child, with DS.Stub
  def reports(other) do
    {:ok, sup} = DynamicSupervisor.start_link(DS.Sup, {:to, self(), []})
    r = start_and_terminate(sup, :told, [restart: :temporary], other)
    {r, receive(do: ({:report, _, reason} -> reason), after: (0 -> :none))}
  end

  # -- 5: children that do not start, or do not stop

  def bad_starts(sup) do
    rs =
      for arg <- [:ignore, :stop, :exit, :raise] do
        case start(sup, {:server, arg}) do
          {:error, {%ArgumentError{}, _}} -> :raised
          other -> other
        end
      end

    {rs, DynamicSupervisor.count_children(sup).specs}
  end

  def start_terminate(sup, kind, opts), do: terminate(sup, start!(sup, kind, opts))

  def terminate_two(sup, kind, opts) do
    a = start!(sup, kind, opts)
    b = start!(sup, kind, opts)
    {terminate(sup, a), terminate(sup, b)}
  end

  # -- 6: which_children, count_children

  def start_two(sup), do: {start(sup, :idle), start(sup, :idle)}

  def look(sup) do
    # Do not silently drop malformed entries or count a pid twice.
    a =
      Enum.map(DynamicSupervisor.which_children(sup), fn
        {:undefined, pid, :worker, [__MODULE__]} when is_pid(pid) -> pid
      end)

    c = DynamicSupervisor.count_children(sup)
    {a, c.specs, c.active, c.workers, c.supervisors}
  end

  def look_after_end(sup) do
    pid = start!(sup, :told, restart: :temporary)
    finish(pid, :normal)

    case which(sup) do
      [] -> :gone
      [^pid] -> :dead_pid_listed
    end
  end

  def look_after_noproc(sup) do
    pid = start!(sup, {:exit, :normal}, restart: :temporary)

    if gone(pid),
      do: DynamicSupervisor.count_children(sup).active,
      else: :monitored_in_time
  end

  def look_restarting(sup) do
    pid = start!(sup, :once, [])
    finish(pid, :boom)
    w = which(sup)
    c = DynamicSupervisor.count_children(sup)
    {w, c.specs, c.active}
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exited, reason}
  end
end

defmodule DS.P do
  # What a run ends with: the results, and which of the processes started
  # during the run live.
  def ends(view), do: {view.result, for({_, alive?} <- view.started, do: alive?)}

  defp live(view), do: length(for {_, true} <- view.started, do: 1)

  # finally: the client's result is one of these
  def result_in(view, name, allowed), do: :lists.member(view.result[name], allowed)

  # finally: of the processes started during the run, n live
  def left(view, n), do: live(view) == n

  # invariants, cover
  def at_most(view, n), do: live(view) <= n
  def exactly(view, n), do: live(view) == n

  # finally: that many were started in all
  def started(view, n), do: length(view.started) == n

  # finally: the living supervisor has an entry for each child that lives,
  # and no other
  def table_right(view) do
    pids = :maps.keys(view.state.sup.children)
    :lists.sort(pids) == :lists.sort(for {pid, true} <- view.started, do: pid)
  end

  # finally: one of two callers got `a` and the other one `b`
  def one_each(view, a, b) do
    r = {view.result.c1, view.result.c2}
    r == {a, b} or r == {b, a}
  end

  def both_started(view),
    do: view.result.c1 == {:ok, :started} and view.result.c2 == {:ok, :started}

  def admitted(view) do
    both_started(view) or one_each(view, {:ok, :started}, {:ok, {:error, :max_children}})
  end

  # finally: after :ok nothing lives; after :not_found the child was
  # replaced before, and the new one lives
  def terminated(view) do
    case view.result.c1 do
      {:ok, :ok} -> live(view) == 0
      {:ok, {:error, :not_found}} -> live(view) == 1
      _ -> false
    end
  end

  # finally: after :ok the restarts are over: the supervisor lives and has
  # no child, instead of trying on until it gives up
  def ended_for_good(view) do
    view.result.c1 != {:ok, :ok} or
      (view.result.sup == :running and map_size(view.state.sup.children) == 0)
  end

  # finally: what one look at the supervisor can say while two are started:
  # which_children first, count_children after it
  def seen(view) do
    {:ok, {which, specs, active, workers, supervisors}} = view.result.c2
    # The starts are sequential in c1 and neither child dies. A snapshot
    # must contain the first k children, in either order.
    children = for {pid, true} <- view.started, do: pid
    k = length(which)

    :lists.sort(which) == :lists.sort(:lists.sublist(children, k)) and
      k <= specs and specs <= 2 and active == specs and workers == specs and supervisors == 0
  end

  def observed(view, count, specs) do
    {:ok, {which, n, _, _, _}} = view.result.c2
    length(which) == count and n == specs
  end
end
