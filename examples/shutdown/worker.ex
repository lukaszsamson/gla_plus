# A worker that accepts a job at once and does it later, and that is
# stopped. A job it has accepted and not yet done when the stop comes is
# nobody's.
#
# The argument says what the worker does with such jobs when it stops:
# :forget does nothing, :hand_on gives them to its successor.
defmodule Example.Worker do
  use GenServer

  def init({mode, journal, successor}), do: {:ok, {mode, journal, successor, []}}

  def handle_call({:submit, job}, _from, {mode, journal, successor, pending}) do
    send(self(), :work)
    {:reply, :accepted, {mode, journal, successor, pending ++ [job]}}
  end

  # answered when the jobs accepted before have been done
  def handle_call(:sync, _from, state), do: {:reply, :ok, state}

  def handle_info(:work, {mode, journal, successor, [job | rest]}) do
    GenServer.cast(journal, {:add, [job]})
    {:noreply, {mode, journal, successor, rest}}
  end

  def terminate(:shutdown, {:forget, _journal, _successor, _pending}), do: :ok

  def terminate(:shutdown, {:hand_on, _journal, successor, pending}),
    do: GenServer.cast(successor, {:add, pending})
end

# the journal of the jobs that are done, and the successor
defmodule Example.Jobs do
  use GenServer

  def init(_), do: {:ok, []}
  def handle_cast({:add, more}, jobs), do: {:noreply, jobs ++ more}
end

defmodule Example.WorkerClients do
  # the jobs that were accepted
  def submit(worker, jobs), do: for(job <- jobs, accepted?(worker, job), do: job)

  defp accepted?(worker, job) do
    GenServer.call(worker, {:submit, job}) == :accepted
  catch
    :exit, _stopped -> false
  end

  def stop(worker), do: GenServer.stop(worker, :shutdown)

  # the two, one after the other: the jobs are done when the stop comes
  def submit_then_stop(worker, jobs) do
    accepted = submit(worker, jobs)
    :ok = GenServer.call(worker, :sync)
    :ok = stop(worker)
    accepted
  end
end

defmodule Example.WorkerLaws do
  def accepted(view), do: elem(view.result.client, 1)
  def done(view), do: view.state.journal
  def handed_on(view), do: view.state.successor

  # for cover: the worker has ended with a job it accepted and had not done
  def stopped_early(view) do
    case view.state.worker do
      {_mode, _journal, _successor, [_ | _]} -> view.alive.worker == false
      _ -> false
    end
  end
end
