defmodule Fix.Handoff do
  @moduledoc false
  # A worker that accepts jobs, does them one at a time, and hands the
  # jobs it has not done to a successor when it is stopped. The client
  # submits while another process stops the worker; what clean_handoff/3
  # is given is what the processes did: the jobs the client was told
  # were accepted, the jobs the sink was sent as done, the jobs the
  # successor was handed.
  #
  # :ok does a job and takes it off the queue in one callback.
  # :drop takes a job off the queue, and does it in a second callback: a
  #   stop in between hands on the queue without it, and it is lost.
  # :duplicate does a job and takes it off the queue in a second
  #   callback: a stop in between hands on a job that is done.
  use GenServer

  def init({mode, sink, successor}), do: {:ok, {mode, sink, successor, [], nil}}

  def handle_call({:job, id}, _from, {mode, sink, successor, queue, current}) do
    send(self(), :work)
    {:reply, :accepted, {mode, sink, successor, queue ++ [id], current}}
  end

  def handle_info(:work, {_mode, _sink, _successor, [], _current} = state),
    do: {:noreply, state}

  def handle_info(:work, {:ok, sink, successor, [id | rest], nil}) do
    send(sink, {:done, id})
    {:noreply, {:ok, sink, successor, rest, nil}}
  end

  def handle_info(:work, {:drop, sink, successor, [id | rest], nil}) do
    send(self(), :finish)
    {:noreply, {:drop, sink, successor, rest, id}}
  end

  def handle_info(:work, {:duplicate, sink, successor, [id | _] = queue, nil}) do
    send(sink, {:done, id})
    send(self(), :finish)
    {:noreply, {:duplicate, sink, successor, queue, id}}
  end

  # a job is in progress: the next one waits for :finish
  def handle_info(:work, state), do: {:noreply, state}

  def handle_info(:finish, {:drop, sink, successor, queue, id}) do
    send(sink, {:done, id})
    send(self(), :work)
    {:noreply, {:drop, sink, successor, queue, nil}}
  end

  def handle_info(:finish, {:duplicate, sink, successor, [_done | rest], _id}) do
    send(self(), :work)
    {:noreply, {:duplicate, sink, successor, rest, nil}}
  end

  def terminate(:shutdown, {_mode, _sink, successor, queue, _current}) do
    GenServer.call(successor, {:take, queue})
    :ok
  end

  def client(worker, ids) do
    for id <- ids, accepted?(worker, id), do: id
  end

  defp accepted?(worker, id) do
    try do
      GenServer.call(worker, {:job, id}, :infinity) == :accepted
    catch
      :exit, _ -> false
    end
  end

  def stopper(worker), do: GenServer.stop(worker, :shutdown)

  defmodule Log do
    @moduledoc false
    # the sink and the successor: what they were sent, in order
    use GenServer
    def init(_), do: {:ok, []}
    def handle_info({:done, id}, ids), do: {:noreply, ids ++ [id]}
    def handle_call({:take, taken}, _from, ids), do: {:reply, :ok, ids ++ taken}
  end

  def accepted(view) do
    case Map.get(view.result, :client) do
      {:ok, ids} -> ids
      _ -> []
    end
  end

  def completed(view), do: view.state.sink || []
  def handed_on(view), do: view.state.successor || []

  # for cover_finally: a job was handed on
  def handed_some(view), do: handed_on(view) != []
end
