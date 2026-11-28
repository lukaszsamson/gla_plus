defmodule GlaPlus.Models.TaskStream do
  @moduledoc """
  `Task.async_stream/3,5` as the model has it: what the call returns, and
  how it is enumerated.

  Elixir's own goes through a process of its own between the caller and
  the tasks and a stream of functions with effects, which the compiler
  does not translate. Here the process that enumerates the stream starts
  the tasks itself: at most `max_concurrency` at a time, each linked to
  it and monitored, and takes their results. As on the BEAM:

    * the results are `{:ok, value}`, in the order of the input (or, with
      `ordered: false`, as they come in);
    * a task that ends with an exit takes its linked caller along; a
      caller that traps exits gets `{:exit, reason}` for that element
      (its tasks are then not linked to it: if it is killed they go on);
    * enumeration that stops early (`Enum.take/2`) kills the tasks that
      are still running.

  Not modelled: the timeout (a task that never answers is waited for),
  `on_timeout`, `zip_input_on_exit`. `max_concurrency` has to be given,
  or the scenario stubs `System.schedulers_online/0`, which is its
  default.

  Not meant to be called on the BEAM.
  """
  defstruct [:enum, :fun, :max, :ordered]

  @doc false
  def new(enum, fun, opts) do
    if Keyword.keys(opts) -- [:max_concurrency, :ordered, :timeout] != [],
      do: GlaPlus.Prelude.unsupported(:task_stream_options)

    %__MODULE__{
      enum: enum,
      fun: fun,
      max: Keyword.get_lazy(opts, :max_concurrency, &System.schedulers_online/0),
      ordered: Keyword.get(opts, :ordered, true)
    }
  end

  # The Enumerable protocol. count/1, member?/2 and slice/1 send Enum
  # back to reduce/3.
  def count(_stream), do: {:error, __MODULE__}
  def member?(_stream, _value), do: {:error, __MODULE__}
  def slice(_stream), do: {:error, __MODULE__}

  def reduce(%__MODULE__{} = stream, acc, fun) do
    items = stream.enum |> Enum.to_list() |> Enum.with_index()
    loop(items, %{}, %{}, 0, make_ref(), stream, acc, fun)
  end

  defp trapping?, do: Process.info(self(), :trap_exit) == {:trap_exit, true}

  # items: not started yet, with their index. running: index => {pid, ref}.
  # done: index => result, not handed out yet. next: the index to hand out.
  defp loop(_items, running, _done, _next, _tag, _stream, {:halt, acc}, _fun) do
    for {_, {pid, ref}} <- running do
      Process.demonitor(ref, [:flush])
      Process.unlink(pid)
      Process.exit(pid, :kill)
    end

    {:halted, acc}
  end

  defp loop(_items, _running, _done, _next, _tag, _stream, {:suspend, _acc}, _fun),
    do: GlaPlus.Prelude.unsupported(:task_stream_suspend)

  defp loop(items, running, done, next, tag, stream, {:cont, acc}, fun) do
    ready = if stream.ordered, do: next, else: done |> Map.keys() |> Enum.min(fn -> nil end)

    cond do
      is_map_key(done, ready) ->
        {result, done} = Map.pop(done, ready)
        loop(items, running, done, next + 1, tag, stream, fun.(result, acc), fun)

      items != [] and map_size(running) < stream.max ->
        [{item, index} | rest] = items
        owner = self()
        task = stream.fun
        run = fn -> send(owner, {tag, index, task.(item)}) end

        # A caller that does not trap exits is linked: a task that fails
        # takes it along, and it takes its tasks along. One that traps
        # gets the failure as a result and no EXIT message (on the BEAM
        # the tasks are linked to a process in between, not to it).
        {pid, ref} =
          if trapping?() do
            spawn_monitor(run)
          else
            pid = spawn_link(run)
            {pid, Process.monitor(pid)}
          end

        loop(
          rest,
          Map.put(running, index, {pid, ref}),
          done,
          next,
          tag,
          stream,
          {:cont, acc},
          fun
        )

      map_size(running) == 0 ->
        {:done, acc}

      true ->
        receive do
          {^tag, index, value} ->
            {{_pid, ref}, running} = Map.pop(running, index)
            Process.demonitor(ref, [:flush])
            done = Map.put(done, index, {:ok, value})
            loop(items, running, done, next, tag, stream, {:cont, acc}, fun)

          {:DOWN, ref, :process, pid, reason} ->
            case Enum.find(running, fn {_, task} -> task == {pid, ref} end) do
              {index, _} ->
                done = Map.put(done, index, {:exit, reason})

                loop(
                  items,
                  Map.delete(running, index),
                  done,
                  next,
                  tag,
                  stream,
                  {:cont, acc},
                  fun
                )

              nil ->
                # a DOWN message of a monitor that is not the stream's: it
                # cannot be put back where it was, so this is not modelled
                GlaPlus.Prelude.unsupported(:task_stream_foreign_down)
            end
        end
    end
  end
end
