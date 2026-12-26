# Clients of the installed Elixir's own Task.async_stream and
# Task.Supervisor.async_stream(_nolink). No upstream code is copied here.
defmodule TS.C do
  @inf [max_concurrency: 2, timeout: :infinity]

  def hang(_), do: Process.sleep(:infinity)
  defp hang_on(x, n), do: if(x == n, do: Process.sleep(:infinity), else: x)
  defp crash_on(x, n), do: if(x == n, do: exit(:boom), else: x)

  # a supervisor that is not linked to its starter
  defp sup(opts \\ []) do
    {:ok, sup} = Task.Supervisor.start_link(opts)
    Process.unlink(sup)
    sup
  end

  # -- 1, 2: one result for each element, order, concurrency

  def ordered3,
    do: [1, 2, 3] |> Task.async_stream(fn x -> x * 2 end, @inf) |> Enum.to_list()

  def unordered3 do
    [1, 2, 3]
    |> Task.async_stream(fn x -> x * 2 end, [ordered: false] ++ @inf)
    |> Enum.to_list()
  end

  def four(ordered?) do
    [1, 2, 3, 4]
    |> Task.async_stream(fn x -> x end, [ordered: ordered?] ++ @inf)
    |> Enum.to_list()
  end

  def crash(trap?) do
    Process.flag(:trap_exit, trap?)
    [1, 2] |> Task.async_stream(fn x -> crash_on(x, 1) end, @inf) |> Enum.to_list()
  end

  def nolink_crash do
    sup()
    |> Task.Supervisor.async_stream_nolink([1, 2], fn x -> crash_on(x, 1) end, @inf)
    |> Enum.to_list()
  end

  def nolink3 do
    sup()
    |> Task.Supervisor.async_stream_nolink([1, 2, 3], fn x -> x * 2 end, @inf)
    |> Enum.to_list()
  end

  # one at a time, each killed: a task that timed out is dead before the
  # next one starts
  def kill_replace do
    [1, 2]
    |> Task.async_stream(fn x -> hang(x) end,
      max_concurrency: 1,
      timeout: 10,
      on_timeout: :kill_task
    )
    |> Enum.to_list()
  end

  # -- 3: timeouts

  def race(list, opts) do
    list
    |> Task.async_stream(fn x -> x end, [max_concurrency: 2, timeout: 2] ++ opts)
    |> Enum.to_list()
  end

  def race_nolink(list, opts) do
    sup()
    |> Task.Supervisor.async_stream_nolink(
      list,
      fn x -> x end,
      [max_concurrency: 2, timeout: 2] ++ opts
    )
    |> Enum.to_list()
  end

  def hang1(opts) do
    [1, 2]
    |> Task.async_stream(fn x -> hang_on(x, 1) end, [max_concurrency: 2, timeout: 10] ++ opts)
    |> Enum.to_list()
  end

  # the exit of on_timeout: :exit is caught, and the caller lives on
  def hang2_caught do
    [1, 2]
    |> Task.async_stream(fn x -> hang(x) end, max_concurrency: 2, timeout: 10)
    |> Enum.to_list()
  catch
    :exit, {:timeout, {mod, fun, _}} -> {:caught, mod, fun}
  end

  # -- 4: the consumer stops early

  def take1,
    do: [1, 2] |> Task.async_stream(fn x -> hang_on(x, 2) end, @inf) |> Enum.take(1)

  def take1_timer do
    [1, 2]
    |> Task.async_stream(fn x -> hang_on(x, 2) end, max_concurrency: 2, timeout: 10)
    |> Enum.take(1)
  end

  def take1_racing,
    do: [1, 2] |> Task.async_stream(fn x -> x end, @inf) |> Enum.take(1)

  def take1_nolink do
    sup()
    |> Task.Supervisor.async_stream_nolink([1, 2], fn x -> x end, @inf)
    |> Enum.take(1)
  end

  def stream_take1 do
    [1, 2]
    |> Task.async_stream(fn x -> hang_on(x, 2) end, @inf)
    |> Stream.take(1)
    |> Enum.to_list()
  end

  def consumer_raises(ordered?) do
    [1, 2]
    |> Task.async_stream(fn x -> hang_on(x, 2) end, [ordered: ordered?] ++ @inf)
    |> Enum.each(fn _ -> throw(:enough) end)
  catch
    :throw, :enough -> :caught
  end

  def input_raises do
    [1, 2]
    |> Stream.map(fn x -> if x == 2, do: throw(:no_more), else: x end)
    |> Task.async_stream(fn x -> hang(x) end, @inf)
    |> Enum.to_list()
  catch
    :throw, :no_more -> :caught
  end

  defp suspend_first do
    [1, 2]
    |> Task.async_stream(fn x -> hang_on(x, 2) end, @inf)
    |> Enumerable.reduce({:cont, []}, fn x, acc -> {:suspend, [x | acc]} end)
  end

  def suspended_halted do
    {:suspended, acc, continue} = suspend_first()
    {:halted, acc} = continue.({:halt, acc})
    acc
  end

  # the stream is dropped while suspended; with keep_alive the process lives
  def suspended_dropped do
    {:suspended, acc, _continue} = suspend_first()
    acc
  end

  # -- 5: the owner, or the helper, is killed from outside

  def kill(pid, reason), do: Process.exit(pid, reason)

  def owner_linked,
    do: [1, 2] |> Task.async_stream(fn x -> hang(x) end, @inf) |> Enum.to_list()

  def owner_sup(:link) do
    sup() |> Task.Supervisor.async_stream([1], fn x -> hang(x) end, @inf) |> Enum.to_list()
  end

  def owner_sup(:nolink) do
    sup()
    |> Task.Supervisor.async_stream_nolink([1], fn x -> hang(x) end, @inf)
    |> Enum.to_list()
  end

  # nobody enforces the timeout of a task that outlives the owner
  def owner_nolink_timeout do
    sup()
    |> Task.Supervisor.async_stream_nolink([1], fn x -> hang(x) end,
      max_concurrency: 1,
      timeout: 10,
      on_timeout: :kill_task
    )
    |> Enum.to_list()
  end

  # the input tells the killer who the helper is: the one link of the caller
  defp telling(list, killer) do
    Stream.map(list, fn x ->
      {:links, [helper]} = Process.info(self(), :links)
      send(killer, {:helper, helper})
      x
    end)
  end

  def kill_helper do
    receive do
      {:helper, pid} -> Process.exit(pid, :kill)
    end
  end

  defp caught(fun) do
    fun.()
  catch
    :exit, {reason, {_mod, :stream, _}} -> {:exited, reason}
  end

  def helper_linked(killer, opts) do
    Process.flag(:trap_exit, true)

    caught(fn ->
      [1]
      |> telling(killer)
      |> Task.async_stream(fn x -> hang(x) end, [max_concurrency: 1] ++ opts)
      |> Enum.to_list()
    end)
  end

  def helper_sup(killer, kind, opts) do
    Process.flag(:trap_exit, true)
    sup = sup()
    opts = [max_concurrency: 1] ++ opts
    input = telling([1], killer)

    caught(fn ->
      stream =
        case kind do
          :link -> Task.Supervisor.async_stream(sup, input, fn x -> hang(x) end, opts)
          :nolink -> Task.Supervisor.async_stream_nolink(sup, input, fn x -> hang(x) end, opts)
        end

      Enum.to_list(stream)
    end)
  end

  # -- 6: the supervisor

  def max_children do
    sup(max_children: 1)
    |> Task.Supervisor.async_stream_nolink([1, 2], fn x -> x end, @inf)
    |> Enum.to_list()
  rescue
    RuntimeError -> :raised
  end

  # every task stays: the second is refused in every run
  def max_children_hanging do
    sup(max_children: 1)
    |> Task.Supervisor.async_stream_nolink([1, 2], fn x -> hang(x) end, @inf)
    |> Enum.to_list()
  rescue
    RuntimeError -> :raised
  end

  def sup_dies(killer, kind) do
    Process.flag(:trap_exit, true)
    sup = sup()
    send(killer, {:helper, sup})

    result =
      try do
        case kind do
          :link -> Task.Supervisor.async_stream(sup, [1, 2], fn x -> x end, @inf)
          :nolink -> Task.Supervisor.async_stream_nolink(sup, [1, 2], fn x -> x end, @inf)
        end
        |> Enum.to_list()
      catch
        :exit, {{reason, _}, {_mod, :stream, _}} -> {:exited, reason}
        :exit, {reason, {_mod, :stream, _}} -> {:exited, reason}
      end

    result
  end

  def zip_crash do
    Process.flag(:trap_exit, true)

    [1, 2]
    |> Task.async_stream(fn x -> crash_on(x, 1) end, [zip_input_on_exit: true] ++ @inf)
    |> Enum.to_list()
  end

  # -- 7: messages that are not the stream's

  def foreign do
    Process.flag(:trap_exit, true)
    me = self()
    fake = make_ref()
    send(me, {:down, {fake, 0}, :normal})
    send(me, {{fake, 0}, :reply})
    linked = spawn_link(fn -> exit(:other) end)
    {watched, mon} = spawn_monitor(fn -> exit(:other) end)

    result =
      [1, 2]
      |> Task.async_stream(fn x -> x end, @inf)
      |> Enum.to_list()

    receive do: ({:down, {^fake, 0}, :normal} -> :ok)
    receive do: ({{^fake, 0}, :reply} -> :ok)
    receive do: ({:EXIT, ^linked, why} when why in [:other, :noproc] -> :ok)
    receive do: ({:DOWN, ^mon, :process, ^watched, why} when why in [:other, :noproc] -> :ok)
    result
  end

  # the two halves of it with one element, small enough for async_signals
  def foreign_one(kind) do
    Process.flag(:trap_exit, true)
    me = self()
    fake = make_ref()
    send(me, {:down, {fake, 0}, :normal})
    send(me, {{fake, 0}, :reply})

    {other, mon} =
      case kind do
        :down -> spawn_monitor(fn -> exit(:other) end)
        :exit -> {spawn_link(fn -> exit(:other) end), nil}
      end

    result = [1] |> Task.async_stream(fn x -> x end, @inf) |> Enum.to_list()

    receive do: ({:down, {^fake, 0}, :normal} -> :ok)
    receive do: ({{^fake, 0}, :reply} -> :ok)

    case kind do
      :down ->
        receive do: ({:DOWN, ^mon, :process, ^other, why} when why in [:other, :noproc] -> :ok)

      :exit ->
        receive do: ({:EXIT, ^other, why} when why in [:other, :noproc] -> :ok)
    end

    result
  end
end

defmodule TS.P do
  # What a run ends with: the clients' results and, of the processes started
  # during the run, how many are still alive.
  def ends(view), do: {view.result, alive(view.started)}

  defp alive(started), do: length(for {_, true} <- started, do: 1)

  # finally: c1's result is one of these
  def result_in(view, allowed), do: :lists.member(view.result.c1, allowed)

  def four_values(view) do
    {:ok, results} = view.result.c1
    :lists.sort(results) == [ok: 1, ok: 2, ok: 3, ok: 4]
  end

  # finally: of the processes started, n live (the supervisor, if any)
  def left(view, n), do: alive(view.started) == n

  # invariants, cover: the first `skip` processes started (supervisor,
  # helper) are no tasks
  def at_most(view, skip, n), do: alive(:lists.nthtail(skip(view, skip), view.started)) <= n
  def exactly(view, skip, n), do: alive(:lists.nthtail(skip(view, skip), view.started)) == n

  defp skip(view, skip), do: min(skip, length(view.started))

  # finally: at most the supervisor, the first process started, is alive
  def sup_only(%{started: []}), do: true
  def sup_only(%{started: [_ | others]}), do: alive(others) == 0

  # finally: each element of a stream under a supervisor that is killed at
  # any moment has its value or an exit, or the stream exits
  def sup_death(view) do
    case view.result.c1 do
      {:ok, [a, b]} -> value_or_exit(a, 1) and value_or_exit(b, 2)
      {:ok, {:exited, reason}} -> :lists.member(reason, [:killed, :noproc])
      _ -> false
    end
  end

  defp value_or_exit({:ok, x}, x), do: true
  defp value_or_exit({:exit, reason}, _), do: :lists.member(reason, [:killed, :noproc])
  defp value_or_exit(_, _), do: false

  # one at a time with timeouts: helper, task, enforcer, task, enforcer
  def one_task(view) do
    case view.started do
      [_, {_, true}, _, {_, true} | _] -> false
      _ -> true
    end
  end
end
