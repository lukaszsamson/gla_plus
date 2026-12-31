defmodule Campaign.LoadQueue do
  @moduledoc false
  @compile {:no_warn_undefined, :gla_code_queue}

  @sample :gla_loader_sample

  # Enter with one pending on_load. No VM code is actually loaded here.
  def drive(a, mode) do
    db = :ets.new(:modules, [:set])
    state = begin_load(db, mode)
    {older, state} = enqueue(state)
    {newer, state} = enqueue(state)
    order = if older == a, do: :a_first, else: :b_first

    {state, attempts} = complete(mode, state, newer)

    roles =
      for pid <- attempts do
        cond do
          pid == older -> :older
          pid == newer -> :newer
          mode == {:arrival, pid} -> :late
        end
      end

    {:state, _, _, _, _, _, _, active, waiting} = state
    true = active == %{} and waiting == %{}
    loaded = :ets.member(db, @sample)

    receive do
      {:gla_code_queue, reply} -> {order, reply, roles, loaded}
    end
  end

  defp begin_load(db, :loader_down) do
    Process.register(self(), :gla_loader_control)
    state = {:state, nil, nil, [], %{}, db, nil, %{}, %{@sample => []}}
    {:keep, state} = :gla_code_queue.schedule_on_load(:file, self(), @sample, state)

    receive do
      :entered -> state
    end
  end

  defp begin_load(db, _) do
    active = %{@sample => {:file, self(), :callback}}
    {:state, nil, nil, [], %{}, db, nil, active, %{@sample => []}}
  end

  def on_load(@sample) do
    send(:gla_loader_control, :entered)
    receive do: (:never -> :ok)
  end

  defp enqueue(state) do
    receive do
      {:load, pid} -> {pid, request(state, pid)}
    end
  end

  defp request(state, pid) do
    {:noreply, state} =
      :gla_code_queue.schedule_or_run_loader(:get_object_code, pid, @sample, state)

    state
  end

  # Kill the waiter at the head of the queue, then release the first
  # callback. The retry monitor must report a process already dead.
  defp complete(:caller_down, state, newer) do
    ref = Process.monitor(newer)
    Process.exit(newer, :kill)
    receive do: ({:DOWN, ^ref, :process, ^newer, :killed} -> :ok)
    state = :gla_code_queue.on_load_down(@sample, :fail, state)

    receive do
      {{:LOADER_DOWN, @sample}, _, :process, ^newer, :noproc} ->
        state = :gla_code_queue.run_loader_next(@sample, state)
        finish([:ok], state)
    end
  end

  defp complete(:loader_down, state, _) do
    {:state, _, _, _, _, _, _, %{@sample => {_, _, worker}}, _} = state
    Process.exit(worker, :kill)

    receive do
      {{:ON_LOAD_DOWN, @sample}, _, :process, ^worker, :killed} ->
        state = :gla_code_queue.on_load_down(@sample, :killed, state)
        finish([:ok], state)
    end
  end

  # Both orders of the late request and the first retry's failure.
  defp complete({:arrival, late}, state, _) do
    state = :gla_code_queue.on_load_down(@sample, :fail, state)
    pid = attempt()
    send(late, :go)
    send(self(), :retry_failed)

    state =
      receive do
        {:load, ^late} ->
          state = request(state, late)
          receive do: (:retry_failed -> :ok)
          finish_attempt(state, pid, :fail)

        :retry_failed ->
          state = finish_attempt(state, pid, :fail)
          {^late, state} = enqueue(state)
          state
      end

    {state, attempts} = finish([:ok], state)
    {state, [pid | attempts]}
  end

  defp complete(:success, state, _) do
    {:gla_code_queue.on_load_down(@sample, :ok, state), []}
  end

  defp complete(:retry, state, _) do
    finish([:ok], :gla_code_queue.on_load_down(@sample, :fail, state))
  end

  defp complete(:failure, state, _) do
    finish([:fail, :fail], :gla_code_queue.on_load_down(@sample, :fail, state))
  end

  defp finish([], state), do: {state, []}

  defp finish([outcome | rest], state) do
    pid = attempt()
    {state, attempts} = finish(rest, finish_attempt(state, pid, outcome))
    {state, [pid | attempts]}
  end

  defp attempt do
    receive do
      {:attempt, pid, ref} ->
        Process.demonitor(ref, [:flush])
        pid
    end
  end

  defp finish_attempt(state, pid, outcome) do
    :gla_code_queue.run_loader({:finish_on_load, :file, outcome}, pid, @sample, state)
  end

  def late(driver) do
    receive do: (:go -> waiter(driver))
  end

  def waiter(driver) do
    send(driver, {:load, self()})
    wait(driver)
  end

  defp wait(driver) do
    receive do
      {:gla_code_queue, {:bytes, :file, ref}} ->
        send(driver, {:attempt, self(), ref})
        wait(driver)

      {:gla_code_queue, reply} ->
        reply
    end
  end

  def loaded(@sample), do: false
  def lookup(state, @sample), do: {:bytes, :file, state}
  def purge(@sample, _keep), do: :ok

  def observed(view) do
    {:ok, {order, first, attempts, loaded}} = view.result.driver
    a = result(view.result.c1)
    b = result(view.result.c2)
    replies = if order == :a_first, do: [first, a, b], else: [first, b, a]

    replies =
      if Map.has_key?(view.result, :c3), do: replies ++ [result(view.result.c3)], else: replies

    {order, {replies, attempts, loaded}}
  end

  defp result({:ok, reply}), do: reply
  defp result({:exit, :killed}), do: :killed

  # quiescent_mailboxes requires all the named clients to be alive.
  def survivors_quiet(view) do
    case {view.result.c1, view.result.c2} do
      {{:exit, :killed}, {:ok, _}} -> view.messages.driver == [] and view.messages.c2 == []
      {{:ok, _}, {:exit, :killed}} -> view.messages.driver == [] and view.messages.c1 == []
      _ -> false
    end
  end

  # Every listed caller joined the queue before the driver could finish.
  # Record a death only when the model observed that specific exit.
  def waiters(view), do: if(Map.has_key?(view.result, :c3), do: [:c1, :c2, :c3], else: [:c1, :c2])

  def outcomes(view) do
    for name <- waiters(view) do
      case view.result[name] do
        {:ok, {:module, @sample}} -> {name, :reply}
        {:ok, {:error, :on_load_failure}} -> {name, :reply}
        {:exit, :killed} -> {name, :died}
        _ -> {name, :missing}
      end
    end
  end

  def oldest_first(view) do
    {_, {_, attempts, _}} = observed(view)
    # When a third waiter races with a failure, test only its turn
    # relative to the oldest, after the first retry.
    List.last(attempts) == :older
  end
end
