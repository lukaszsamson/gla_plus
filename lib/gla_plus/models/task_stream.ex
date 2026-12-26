defmodule GlaPlus.Models.TaskStream do
  @moduledoc """
  `Task.async_stream/3,5` and `Task.Supervisor.async_stream/4,6` (and
  `async_stream_nolink`) as the model has them.

  Elixir's own returns a function as the stream; which function a value
  is cannot be told by the compiler without trying every closure of the
  scenario, so the model returns this struct instead and enumerates it
  with `reduce/3` below. That function and the monitor process it
  starts follow `stream/7` of Elixir's Task.Supervised (Apache-2.0)
  1.21 statement by statement, and of 1.19 and 1.20 where they differ and
  the running Elixir is one of these: how a task is monitored (a linked
  one from its start in 1.21, by a request of its own before) and what it
  is told:

    * the options are checked when the stream is made;
    * a process between the caller and the tasks starts the tasks, is
      linked to them, monitors the caller and holds the timers;
    * the input is taken one element at a time, as a task becomes free,
      from one enumeration of it that is suspended in between;
    * the tasks are Elixir's own (`reply/3` of the same module), under the
      task supervisor where there is one;
    * `timeout`, `on_timeout`, `ordered`, `zip_input_on_exit`.

  Left out: a stream that is suspended (zipped with another one), and
  the helper process that kills a task that timed out if the monitor
  process dies between unlinking and killing it.

  Not meant to be called on the BEAM.
  """
  defstruct [:enum, :fun, :options, :kind]

  # (the Elixir this library is compiled with is the one whose task code
  # the model runs)
  @task_announces Version.match?(System.version(), ">= 1.21.0-dev")

  @doc false
  # kind: :link, or {supervisor, :link | :nolink, shutdown}
  def new(enum, fun, opts, kind) do
    # (Task.Supervised.validate_stream_options/1)
    max_concurrency = Keyword.get_lazy(opts, :max_concurrency, &System.schedulers_online/0)
    on_timeout = Keyword.get(opts, :on_timeout, :exit)
    timeout = Keyword.get(opts, :timeout, 5000)

    if not (is_integer(max_concurrency) and max_concurrency > 0) do
      raise ArgumentError, ":max_concurrency must be an integer greater than zero"
    end

    if on_timeout not in [:exit, :kill_task] do
      raise ArgumentError, ":on_timeout must be either :exit or :kill_task"
    end

    if not ((is_integer(timeout) and timeout >= 0) or timeout == :infinity) do
      raise ArgumentError, ":timeout must be either a positive integer or :infinity"
    end

    %__MODULE__{
      enum: enum,
      fun: fun,
      kind: kind,
      options: %{
        max_concurrency: max_concurrency,
        on_timeout: on_timeout,
        timeout: timeout,
        ordered: Keyword.get(opts, :ordered, true),
        zip_input_on_exit: Keyword.get(opts, :zip_input_on_exit, false)
      }
    }
  end

  # The Enumerable protocol. count/1, member?/2 and slice/1 send Enum
  # back to reduce/3.
  def count(_stream), do: {:error, __MODULE__}
  def member?(_stream, _value), do: {:error, __MODULE__}
  def slice(_stream), do: {:error, __MODULE__}

  def reduce(%__MODULE__{enum: enumerable, fun: fun, options: options, kind: kind}, acc, reducer) do
    # The input, one element at a time: one enumeration of it, suspended
    # after every element (so an input with effects has them once).
    next = &Enumerable.reduce(enumerable, &1, fn x, acc -> {:suspend, [x | acc]} end)
    parent = self()
    owner = {node(), parent, parent}
    callers = [parent | Process.get(:"$callers", [])]
    {:trap_exit, trap_exit?} = Process.info(parent, :trap_exit)
    spawn = spawner(kind, owner)

    {monitor_pid, monitor_ref} =
      Process.spawn(fn -> stream_monitor(parent, spawn, trap_exit?, options.timeout) end, [
        :link,
        :monitor
      ])

    send(monitor_pid, {parent, monitor_ref})

    config =
      Map.merge(options, %{
        reducer: reducer,
        monitor_pid: monitor_pid,
        monitor_ref: monitor_ref,
        callers: callers,
        fun: fun
      })

    stream_reduce(acc, options.max_concurrency, 0, 0, %{}, next, config)
  end

  defp where(timeout), do: {Task.Supervised, :stream, [timeout]}

  # What the monitor process calls to start one task. Before 1.21 it asks
  # for the monitor of a linked task afterwards, as of one under a
  # supervisor: a task that has ended by then is reported as :noproc.
  # (`$ancestors` of a linked task: the monitor process, which has none
  # itself. One under a supervisor has the supervisor's, from its own code.)
  if @task_announces do
    defp spawner(:link, owner) do
      fn ->
        ancestors = [self()]

        {pid, ref} =
          Process.spawn(fn -> Task.Supervised.reply(owner, ancestors, :nomonitor) end, [
            :link,
            :monitor
          ])

        {:ok, :link, pid, ref}
      end
    end
  else
    defp spawner(:link, owner) do
      fn ->
        ancestors = [self()]
        {:ok, :link, spawn_link(fn -> Task.Supervised.reply(owner, ancestors, :nomonitor) end)}
      end
    end
  end

  defp spawner({supervisor, link_type, shutdown}, owner) do
    fn ->
      # (Task.Supervisor.start_child_with_spec/4)
      request = {:start_task, [owner, :monitor], :temporary, shutdown}

      case GenServer.call(supervisor, request, :infinity) do
        {:ok, pid} ->
          if link_type == :link, do: Process.link(pid)
          {:ok, link_type, pid}

        {:error, :max_children} ->
          {:error, :max_children}
      end
    end
  end

  defp stream_reduce({:halt, acc}, _max, _spawned, _delivered, _waiting, next, config) do
    stream_close(config)
    is_function(next) && next.({:halt, []})
    {:halted, acc}
  end

  defp stream_reduce({:suspend, _acc}, _max, _spawned, _delivered, _waiting, _next, _config),
    do: GlaPlus.Prelude.unsupported(:task_stream_suspend)

  defp stream_reduce({:cont, acc}, _max, spawned, delivered, _waiting, next, config)
       when spawned == delivered and next == :done do
    stream_close(config)
    {:done, acc}
  end

  defp stream_reduce({:cont, acc}, max, spawned, delivered, waiting, next, config)
       when max == 0
       when next == :done do
    %{
      monitor_pid: monitor_pid,
      monitor_ref: monitor_ref,
      timeout: timeout,
      on_timeout: on_timeout,
      zip_input_on_exit: zip_input_on_exit?,
      ordered: ordered?
    } = config

    receive do
      {{^monitor_ref, position}, reply} ->
        %{^position => {:running, _element}} = waiting
        waiting = Map.put(waiting, position, {:ok, reply})
        stream_reduce({:cont, acc}, max, spawned, delivered, waiting, next, config)

      {kind, {^monitor_ref, position}, reason} when kind in [:down, :timed_out] ->
        result =
          case waiting do
            %{^position => {:ok, _} = ok} ->
              ok

            %{^position => {:running, element}} when kind == :down ->
              if zip_input_on_exit?, do: {:exit, {element, reason}}, else: {:exit, reason}

            %{^position => {:running, element}} when kind == :timed_out ->
              if on_timeout == :exit do
                stream_cleanup_inbox(monitor_pid, monitor_ref)
                exit({:timeout, where(timeout)})
              else
                if zip_input_on_exit?, do: {:exit, {element, :timeout}}, else: {:exit, :timeout}
              end
          end

        if ordered? do
          waiting = Map.put(waiting, position, {:done, result})
          stream_deliver({:cont, acc}, max + 1, spawned, delivered, waiting, next, config)
        else
          pair = deliver_now(result, acc, next, config)
          waiting = Map.delete(waiting, position)
          stream_reduce(pair, max + 1, spawned, delivered + 1, waiting, next, config)
        end

      {:DOWN, ^monitor_ref, _, _, reason} ->
        stream_cleanup_inbox(monitor_pid, monitor_ref)
        exit({reason, where(timeout)})
    end
  end

  defp stream_reduce({:cont, acc}, max, spawned, delivered, waiting, next, config) do
    # (The result is taken out of the try before it is used: in the model
    # a call in the else part of a try is not the last call, and the
    # stack would grow with the input.)
    fetched =
      try do
        {:next, next.({:cont, []})}
      catch
        kind, reason -> {:caught, kind, reason, __STACKTRACE__}
      end

    case fetched do
      {:caught, kind, reason, stacktrace} ->
        stream_close(config)
        :erlang.raise(kind, reason, stacktrace)

      {:next, {:suspended, [value], next}} ->
        waiting = stream_spawn(value, spawned, waiting, config)
        stream_reduce({:cont, acc}, max - 1, spawned + 1, delivered, waiting, next, config)

      {:next, {_, [value]}} ->
        waiting = stream_spawn(value, spawned, waiting, config)
        stream_reduce({:cont, acc}, max - 1, spawned + 1, delivered, waiting, :done, config)

      {:next, {_, []}} ->
        stream_reduce({:cont, acc}, max, spawned, delivered, waiting, :done, config)
    end
  end

  defp deliver_now(reply, acc, next, config) do
    %{reducer: reducer} = config

    try do
      reducer.(reply, acc)
    catch
      kind, reason ->
        is_function(next) && next.({:halt, []})
        stream_close(config)
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  defp stream_deliver({:suspend, _acc}, _max, _spawned, _delivered, _waiting, _next, _config),
    do: GlaPlus.Prelude.unsupported(:task_stream_suspend)

  defp stream_deliver({:halt, acc}, max, spawned, delivered, waiting, next, config) do
    stream_reduce({:halt, acc}, max, spawned, delivered, waiting, next, config)
  end

  defp stream_deliver({:cont, acc}, max, spawned, delivered, waiting, next, config) do
    %{reducer: reducer} = config

    case waiting do
      %{^delivered => {:done, reply}} ->
        reduced =
          try do
            {:pair, reducer.(reply, acc)}
          catch
            kind, reason -> {:caught, kind, reason, __STACKTRACE__}
          end

        case reduced do
          {:caught, kind, reason, stacktrace} ->
            is_function(next) && next.({:halt, []})
            stream_close(config)
            :erlang.raise(kind, reason, stacktrace)

          {:pair, pair} ->
            waiting = Map.delete(waiting, delivered)
            stream_deliver(pair, max, spawned, delivered + 1, waiting, next, config)
        end

      %{} ->
        stream_reduce({:cont, acc}, max, spawned, delivered, waiting, next, config)
    end
  end

  defp stream_close(%{monitor_pid: monitor_pid, monitor_ref: monitor_ref, timeout: timeout}) do
    send(monitor_pid, {:stop, monitor_ref})

    receive do
      {:DOWN, ^monitor_ref, _, _, :normal} ->
        stream_cleanup_inbox(monitor_pid, monitor_ref)
        :ok

      {:DOWN, ^monitor_ref, _, _, reason} ->
        stream_cleanup_inbox(monitor_pid, monitor_ref)
        exit({reason, where(timeout)})
    end
  end

  defp stream_cleanup_inbox(monitor_pid, monitor_ref) do
    receive do
      {:EXIT, ^monitor_pid, _} -> stream_cleanup_inbox(monitor_ref)
    after
      0 -> stream_cleanup_inbox(monitor_ref)
    end
  end

  defp stream_cleanup_inbox(monitor_ref) do
    receive do
      {{^monitor_ref, _}, _} ->
        stream_cleanup_inbox(monitor_ref)

      {kind, {^monitor_ref, _}, _} when kind in [:down, :timed_out, :spawned] ->
        stream_cleanup_inbox(monitor_ref)
    after
      0 ->
        :ok
    end
  end

  defp stream_spawn(value, spawned, waiting, config) do
    %{
      monitor_pid: monitor_pid,
      monitor_ref: monitor_ref,
      timeout: timeout,
      callers: callers,
      fun: fun,
      zip_input_on_exit: zip_input_on_exit?
    } = config

    send(monitor_pid, {:spawn, spawned})

    receive do
      {:spawned, {^monitor_ref, ^spawned}, pid} ->
        mfa_with_value = {:erlang, :apply, [fun, [value]]}
        send(pid, {self(), {monitor_ref, spawned}, self(), callers, mfa_with_value})
        stored_value = if zip_input_on_exit?, do: value, else: nil
        Map.put(waiting, spawned, {:running, stored_value})

      {kind, {^monitor_ref, ^spawned}, _reason} = message when kind in [:down, :timed_out] ->
        send(self(), message)
        stored_value = if zip_input_on_exit?, do: value, else: nil
        Map.put(waiting, spawned, {:running, stored_value})

      {:max_children, ^monitor_ref} ->
        stream_close(config)

        raise """
        reached the maximum number of tasks for this task supervisor. The maximum number \
        of tasks that are allowed to run at the same time under this supervisor can be \
        configured with the :max_children option passed to Task.Supervisor.start_link/1. When \
        using async_stream or async_stream_nolink, make sure to configure :max_concurrency to \
        be lower or equal to :max_children and pay attention to whether other tasks are also \
        spawned under the same task supervisor.\
        """

      {:DOWN, ^monitor_ref, _, ^monitor_pid, reason} ->
        stream_cleanup_inbox(monitor_pid, monitor_ref)
        exit({reason, where(timeout)})
    end
  end

  # The process between the caller and the tasks.
  defp stream_monitor(parent_pid, spawn, trap_exit?, timeout) do
    Process.flag(:trap_exit, trap_exit?)
    parent_ref = Process.monitor(parent_pid)

    receive do
      {^parent_pid, monitor_ref} ->
        config = %{
          parent_pid: parent_pid,
          parent_ref: parent_ref,
          spawn: spawn,
          monitor_ref: monitor_ref,
          timeout: timeout
        }

        stream_monitor_loop(%{}, config)

      {:DOWN, ^parent_ref, _, _, reason} ->
        exit(reason)
    end
  end

  defp stream_monitor_loop(running_tasks, config) do
    %{spawn: spawn, parent_pid: parent_pid, monitor_ref: monitor_ref} = config

    receive do
      {:spawn, position} ->
        case spawn.() do
          {:ok, type, pid, ref} ->
            send(parent_pid, {:spawned, {monitor_ref, position}, pid})
            stream_monitor_spawned(running_tasks, position, type, pid, ref, config)

          {:ok, type, pid} ->
            ref = Process.monitor(pid)

            # Elixir 1.21 tells the task, which tells the caller (so that
            # the caller hears of the task from the task); 1.20 tells the
            # caller. The task is Elixir's own code: as it expects it.
            if @task_announces,
              do: send(pid, {:spawned, {monitor_ref, position}}),
              else: send(parent_pid, {:spawned, {monitor_ref, position}, pid})

            stream_monitor_spawned(running_tasks, position, type, pid, ref, config)

          {:error, :max_children} ->
            send(parent_pid, {:max_children, monitor_ref})
            stream_waiting_for_stop_loop(running_tasks, config)
        end

      {:DOWN, ref, _, _, reason} when is_map_key(running_tasks, ref) ->
        {task, running_tasks} = Map.pop(running_tasks, ref)
        %{position: position, timer_ref: timer_ref, timed_out?: timed_out?} = task
        if timer_ref != nil, do: Process.cancel_timer(timer_ref)
        message_kind = if(timed_out?, do: :timed_out, else: :down)
        send(parent_pid, {message_kind, {monitor_ref, position}, reason})
        stream_monitor_loop(running_tasks, config)

      {:timeout, {^monitor_ref, ref}} ->
        running_tasks =
          case running_tasks do
            %{^ref => %{pid: pid, timed_out?: false} = task_info} ->
              Process.unlink(pid)
              Process.exit(pid, :kill)
              Map.put(running_tasks, ref, %{task_info | timed_out?: true})

            _other ->
              running_tasks
          end

        stream_monitor_loop(running_tasks, config)

      {:EXIT, _, _} ->
        stream_monitor_loop(running_tasks, config)

      other ->
        handle_stop_or_parent_down(other, running_tasks, config)
        stream_monitor_loop(running_tasks, config)
    end
  end

  defp stream_monitor_spawned(running_tasks, position, type, pid, ref, config) do
    %{monitor_ref: monitor_ref, timeout: timeout} = config

    timer_ref =
      case timeout do
        :infinity -> nil
        timeout -> Process.send_after(self(), {:timeout, {monitor_ref, ref}}, timeout)
      end

    running_tasks =
      Map.put(running_tasks, ref, %{
        position: position,
        type: type,
        pid: pid,
        timer_ref: timer_ref,
        timed_out?: false
      })

    stream_monitor_loop(running_tasks, config)
  end

  defp stream_waiting_for_stop_loop(running_tasks, config) do
    receive do
      message ->
        handle_stop_or_parent_down(message, running_tasks, config)
        stream_waiting_for_stop_loop(running_tasks, config)
    end
  end

  defp handle_stop_or_parent_down({:stop, monitor_ref}, running_tasks, %{monitor_ref: monitor_ref}) do
    Process.flag(:trap_exit, true)
    for {_ref, %{pid: pid}} <- running_tasks, do: Process.exit(pid, :kill)

    for {ref, _task} <- running_tasks do
      receive do
        {:DOWN, ^ref, _, _, _} -> :ok
      end
    end

    exit(:normal)
  end

  defp handle_stop_or_parent_down({:DOWN, parent_ref, _, _, reason}, running_tasks, %{
         parent_ref: parent_ref
       }) do
    for {_ref, %{type: :link, pid: pid}} <- running_tasks, do: Process.exit(pid, reason)
    exit(reason)
  end

  defp handle_stop_or_parent_down(_other, _running_tasks, _config), do: :ok
end
