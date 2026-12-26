# Children, clients and laws for OTP's own supervisor.erl, used through
# Elixir's Supervisor. No upstream code is copied here.
defmodule SV.Sup do
  def init({opts, children}), do: Supervisor.init(children, opts)
end

defmodule SV.C do
  # -- the children: plain linked processes, fewer steps than a GenServer

  def child(kind), do: {:ok, spawn_link(__MODULE__, :work, [kind])}

  # The first start works, the next `n` fail, and all after them work. This
  # runs in the supervisor.
  def flaky(id, n) do
    starts = Process.get(id, 0)
    Process.put(id, starts + 1)
    if starts >= 1 and starts <= n, do: {:error, :nope}, else: child(:told)
  end

  def broken, do: {:error, :nope}

  def work(:idle), do: Process.sleep(:infinity)
  def work(:told), do: receive(do: ({:end, reason} -> exit(reason)))

  # ignores every exit signal but :kill
  def work(:stubborn) do
    Process.flag(:trap_exit, true)
    Process.sleep(:infinity)
  end

  # needs that many ms to end
  def work({:slow, ms}) do
    Process.flag(:trap_exit, true)

    receive do
      {:EXIT, _, _} ->
        Process.sleep(ms)
        exit(:shutdown)
    end
  end

  # ends by itself as soon as it runs
  def work({:exit, reason}), do: exit(reason)

  # -- helpers

  # the pid of a child, :restarting or :undefined; :none without a spec
  defp pid(sup, id), do: find(Supervisor.which_children(sup), id)

  defp find([{id, pid, _, _} | _], id), do: pid
  defp find([_ | rest], id), do: find(rest, id)
  defp find([], _), do: :none

  # The next child of that id: not the one that has ended (the supervisor
  # may not have heard of it), nor one that waits for its start.
  defp next(sup, id, old) do
    case pid(sup, id) do
      new when is_pid(new) and new != old ->
        new

      _ ->
        Process.sleep(1)
        next(sup, id, old)
    end
  end

  # the child has ended, and this process knows it
  defp finish(pid, reason) do
    ref = Process.monitor(pid)
    send(pid, {:end, reason})
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
  end

  defp tag({:ok, pid}) when is_pid(pid), do: :started
  defp tag({:ok, :undefined}), do: :ignored
  defp tag({:error, {:already_started, _}}), do: {:error, :already_started}
  defp tag(other), do: other

  # -- the callers: a value without pids, or {:exited, reason}

  def stop(sup), do: Supervisor.stop(sup)
  def kill(pid), do: Process.exit(pid, :kill)

  # ends the child of that id with `reason`
  def finish_child(sup, id, reason) do
    finish(pid(sup, id), reason)
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exited, reason}
  end

  # the same without waiting, for a child that may be down already
  def tell(sup, id, reason) do
    pid = pid(sup, id)
    if is_pid(pid), do: send(pid, {:end, reason})
    :told
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exited, reason}
  end

  # the same for whatever child of that id there is, twice: the second may be
  # one that was started again
  def tell_new(sup, id, reason) do
    tell(sup, id, reason)
    tell(sup, id, reason)
  end

  def call_stop(sup) do
    Supervisor.stop(sup)
  catch
    :exit, _ -> :exited
  end

  # two children end at once
  def both(sup, a, b, reason_a, reason_b) do
    {pa, pb} = {pid(sup, a), pid(sup, b)}
    send(pa, {:end, reason_a})
    send(pb, {:end, reason_b})
    :told
  end

  # n crashes of the child `id`, `ms` apart; then the supervisor is asked
  # something, to see that it lives
  def crashes(sup, id, n, ms) do
    crash_again(sup, id, n, ms, nil)
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exited, reason}
  end

  defp crash_again(sup, id, 0, _ms, old) do
    next(sup, id, old)
    :survived
  end

  defp crash_again(sup, id, n, ms, old) do
    pid = next(sup, id, old)
    finish(pid, :boom)
    if n > 1, do: Process.sleep(ms)
    crash_again(sup, id, n - 1, ms, pid)
  end

  # two ends of significant children one after the other; is the supervisor
  # there after the first?
  def ends_in_turn(sup, a, b) do
    pb = pid(sup, b)
    finish(pid(sup, a), :normal)
    alive = is_pid(pid(sup, b))
    finish(pb, :normal)
    {:alive_between, alive}
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exited, reason}
  end

  def terminate(sup, id), do: call(fn -> Supervisor.terminate_child(sup, id) end)
  def restart(sup, id), do: call(fn -> tag(Supervisor.restart_child(sup, id)) end)
  def delete(sup, id), do: call(fn -> Supervisor.delete_child(sup, id) end)

  # start_child/2 with the id of a child that is there
  def start_same(sup, id) do
    call(fn ->
      tag(Supervisor.start_child(sup, %{id: id, start: {__MODULE__, :child, [:told]}}))
    end)
  end

  defp call(fun) do
    fun.()
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exited, reason}
  end

  # ends the child and then asks for something
  def crash_then(sup, id, fun, target) do
    finish(pid(sup, id), :boom)
    apply(__MODULE__, fun, [sup, target])
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exited, reason}
  end

  def terminate_then(sup, id, fun, other) do
    :ok = Supervisor.terminate_child(sup, id)
    send(other, :go)
    apply(__MODULE__, fun, [sup, id])
  end

  def on_go(sup, id, fun), do: receive(do: (:go -> apply(__MODULE__, fun, [sup, id])))

  # who starts the supervisor itself
  def start_link(opts, children) do
    Process.flag(:trap_exit, true)

    case Supervisor.start_link(children, opts) do
      {:ok, _} -> :started
      {:error, {:shutdown, {:failed_to_start_child, id, reason}}} -> {:failed, id, reason}
    end
  end

  def parent(opts, children, reason) do
    {:ok, _} = Supervisor.start_link(children, opts)
    exit(reason)
  end

  # what the supervisor says of itself: {id, :pid | :restarting | :undefined}
  # in start order, and the counts, asked for after it
  def look(sup) do
    w = Supervisor.which_children(sup)
    c = Supervisor.count_children(sup)
    {said(w, []), c.specs, c.active}
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exited, reason}
  end

  defp said([{id, pid, :worker, [__MODULE__]} | rest], acc),
    do: said(rest, [{id, if(is_pid(pid), do: :pid, else: pid)} | acc])

  defp said([], acc), do: acc

  def crash_and_look(sup, id) do
    finish(pid(sup, id), :boom)
    look(sup)
  catch
    :exit, {reason, {GenServer, :call, _}} -> {:exited, reason}
  end

  # the child has ended before this process monitors it
  def look_noproc(sup, id) do
    pid = pid(sup, id)

    if is_pid(pid) do
      ref = Process.monitor(pid)

      receive do
        {:DOWN, ^ref, _, _, :noproc} -> look(sup)
        {:DOWN, ^ref, _, _, _} -> :monitored_in_time
      end
    else
      pid
    end
  end
end

defmodule SV.P do
  # The state of supervisor.erl: {:state, name, strategy, {ids, db}, ...},
  # ids in reverse start order; {:child, pid, id, mfargs, restart, ...}.

  # What a run ends with: the results, and which of the processes started
  # during the run live.
  def ends(view), do: {view.result, for({_, alive?} <- view.started, do: alive?)}

  defp live(view), do: for({pid, true} <- view.started, do: pid)

  # the children's pids in the supervisor's table, in start order
  defp table(view) do
    {ids, db} = elem(view.state.sup, 3)
    for id <- :lists.reverse(ids), do: elem(:maps.get(id, db), 1)
  end

  defp entry(view, id) do
    {_, db} = elem(view.state.sup, 3)

    case db do
      %{^id => child} -> elem(child, 1)
      _ -> :none
    end
  end

  # finally: that many were started in all
  def started(view, n), do: length(view.started) == n

  # finally: the living supervisor has the pid of each child that lives and no
  # other, and they were started in the order of the table
  def in_order(view) do
    pids = for pid <- table(view), is_pid(pid), do: pid
    pids == live(view)
  end

  # the same without the order (one_for_one)
  def table_right(view) do
    pids = for pid <- table(view), is_pid(pid), do: pid
    :lists.sort(pids) == :lists.sort(live(view))
  end

  def all_running(view), do: everybody_a_pid(table(view))
  defp everybody_a_pid([pid | rest]), do: is_pid(pid) and everybody_a_pid(rest)
  defp everybody_a_pid([]), do: true

  # finally: nobody asked for the end of the child `id`: it runs, if the
  # supervisor does
  def runs(view, id), do: view.result.sup != :running or is_pid(entry(view, id))

  def entry_is(view, id, what), do: entry(view, id) == what

  # finally (lifecycle: true): the children, by the number of their start,
  # ended in this order
  def exits_are(view, order), do: exits(view) == order

  # ... or in one of these
  def exits_in(view, orders), do: :lists.member(exits(view), orders)

  defp exits(view) do
    pids = for {pid, _} <- view.started, do: pid
    for {:exit, pid, _} <- view.history, n = index(pids, pid, 1), n > 0, do: n
  end

  defp index([pid | _], pid, n), do: n
  defp index([_ | rest], pid, n), do: index(rest, pid, n + 1)
  defp index([], _, _), do: 0

  # finally (lifecycle: true): the child of that start ended with that reason
  def ended_with(view, n, reason) do
    {pid, _} = :lists.nth(n, view.started)
    [reason] == for({:exit, ^pid, r} <- view.history, do: r)
  end

  # finally: after :ok to c1's terminate_child the child `id` is down for good
  def terminated(view, id) do
    view.result.c1 != {:ok, :ok} or view.result.sup != :running or
      entry(view, id) == :undefined
  end

  # finally: one of two callers got `a` and the other one `b`, in one of
  # these pairs
  def pair_in(view, pairs), do: :lists.member({view.result.c1, view.result.c2}, pairs)

  # eventually, leads_to
  def crashed(view), do: match?([{_, false} | _], view.started)

  def recovered(view), do: match?([{_, false}, {_, true} | _], view.started)

  def sup_ended(view), do: view.result.sup == {:exit, :shutdown}
end
