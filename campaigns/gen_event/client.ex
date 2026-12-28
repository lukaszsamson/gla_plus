defmodule Campaign.Event do
  @old {__MODULE__, :old}
  @new {__MODULE__, :new}
  @other {__MODULE__, :other}

  def init(:other), do: {:ok, {:other, []}}
  def init(mode) when mode in [:remove, :supervise], do: {:ok, {:remove, [:seed]}}
  def init(mode) when mode in [:replace, :reject], do: {:ok, {:old, [:seed]}}
  def init({:reject, history}), do: {:error, history}
  def init({mode, :error}) when mode in [:remove, :supervise], do: {:ok, {:new, [:missing]}}
  def init({_, history}), do: {:ok, {:new, history}}

  def handle_event(:tick, {:remove, _}), do: :remove_handler
  def handle_event(:tick, {id, history}), do: {:ok, {id, [id | history]}}

  def terminate(reason, {_, history}) when reason in [:read, :transfer, :remove_handler],
    do: history

  def run(mode, order) do
    {:ok, manager} = :gen_event.start_link()
    :ok = :gen_event.add_handler(manager, @other, :other)
    :ok = :gen_event.add_sup_handler(manager, @old, mode)
    reply = race(manager, mode, order)

    # Reading by deletion exercises both the returned state and supervisor notification.
    new = :gen_event.delete_handler(manager, @new, :read)
    [:other] = :gen_event.delete_handler(manager, @other, :read)
    [] = :gen_event.which_handlers(manager)
    {reply, new, exits()}
  end

  defp race(manager, mode, order) do
    me = self()

    notifier =
      spawn(fn ->
        receive do: (:go -> :ok)
        :ok = :gen_event.sync_notify(manager, :tick)
        send(me, :notified)
      end)

    # The BEAM controls put a barrier on either side of the swap.
    if order != :swap_first, do: send(notifier, :go)
    if order == :notify_first, do: await_notify()
    reply = swap(manager, mode)
    if order == :swap_first, do: send(notifier, :go)
    if order != :notify_first, do: await_notify()
    reply
  end

  defp await_notify, do: receive(do: (:notified -> :ok))

  defp swap(manager, :supervise),
    do: :gen_event.swap_sup_handler(manager, {@old, :transfer}, {@new, :supervise})

  defp swap(manager, mode), do: :gen_event.swap_handler(manager, {@old, :transfer}, {@new, mode})

  # All exit messages and the final which_handlers reply come from the manager.
  defp exits do
    receive do
      {:gen_event_EXIT, @old, {:swapped, @new, pid}} when pid == self() -> [:swapped | exits()]
      {:gen_event_EXIT, @old, :normal} -> [:removed | exits()]
      {:gen_event_EXIT, @new, :normal} -> [:deleted | exits()]
      {:gen_event_EXIT, _, _} -> [:unexpected | exits()]
    after
      0 -> []
    end
  end

  # Only the model replaces proc_lib's startup handshake.
  def start(:gen, :init_it, [:gen_event, caller, parent, mod, [], []], :infinity, []) do
    pid = spawn_link(fn -> :gen_event.init_it(caller, parent, self(), mod, [], []) end)
    receive do: ({:ack, ^pid, result} -> result)
  end

  def ack(caller, result) do
    send(caller, {:ack, self(), result})
    :ok
  end

  def supervised(view) do
    {:ok, {:ok, _, exits}} = view.result.c1
    :deleted in exits
  end

  def observed(view), do: elem(view.result.c1, 1)
end
