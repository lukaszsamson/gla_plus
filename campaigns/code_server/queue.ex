defmodule Campaign.LoadQueue do
  @moduledoc false
  @compile {:no_warn_undefined, :code_server}

  @sample :gla_loader_sample

  # Enter with one pending on_load. No VM code is actually loaded here.
  def drive(a, [first | rest]) do
    db = :ets.new(:modules, [:set])
    active = %{@sample => {:file, self(), :callback}}
    state = {:state, nil, nil, [], %{}, db, nil, active, %{@sample => []}}

    {older, state} = enqueue(state)
    {newer, state} = enqueue(state)
    order = if older == a, do: :a_first, else: :b_first

    state = :code_server.on_load_down(@sample, first, state)
    {state, attempts} = finish(rest, state, newer)
    {:state, _, _, _, _, _, _, active, waiting} = state
    true = active == %{} and waiting == %{}
    loaded = :ets.member(db, @sample)

    receive do
      {:code_server, reply} -> {order, reply, attempts, loaded}
    end
  end

  defp enqueue(state) do
    receive do
      {:load, pid} ->
        {:noreply, state} =
          :code_server.schedule_or_run_loader(:get_object_code, pid, @sample, state)

        {pid, state}
    end
  end

  defp finish([], state, _), do: {state, []}

  defp finish([outcome | rest], state, newer) do
    receive do
      {:attempt, pid, ref} ->
        Process.demonitor(ref)
        action = {:finish_on_load, :file, outcome}
        state = :code_server.run_loader(action, pid, @sample, state)
        {state, attempts} = finish(rest, state, newer)
        role = if pid == newer, do: :newer, else: :older
        {state, [role | attempts]}
    end
  end

  def waiter(driver) do
    send(driver, {:load, self()})
    wait(driver)
  end

  defp wait(driver) do
    receive do
      {:code_server, {:bytes, :file, ref}} ->
        send(driver, {:attempt, self(), ref})
        wait(driver)

      {:code_server, reply} ->
        reply
    end
  end

  def loaded(@sample), do: false
  def lookup(state, @sample), do: {:bytes, :file, state}
  def purge(@sample, _keep), do: :ok

  def observed(view) do
    {:ok, {order, first, attempts, loaded}} = view.result.driver
    {:ok, a} = view.result.c1
    {:ok, b} = view.result.c2
    replies = if order == :a_first, do: [first, a, b], else: [first, b, a]
    {order, {replies, attempts, loaded}}
  end

  def oldest_first(view) do
    {_, {_, [next | _], _}} = observed(view)
    next == :older
  end
end
