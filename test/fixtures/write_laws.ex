defmodule Fix.WriteLaws do
  @moduledoc false
  # Small programs for the write laws of step 133: a client that asks
  # again after a timeout, a server that is killed between its answer
  # and its write to disk, and two owners of one resource with fencing
  # tokens. Each has a buggy and a fixed variant; what a law is given
  # is what the processes did in the run.

  ## A request asked again after a timeout

  defmodule Ledger do
    @moduledoc false
    use GenServer

    # :each applies every request it is given; :dedupe remembers the
    # ids it has applied and answers a repeated one without applying it
    def init(mode), do: {:ok, {mode, []}}

    def handle_call({:apply, id}, _from, {:each, applied}),
      do: {:reply, :ok, {:each, [id | applied]}}

    def handle_call({:apply, id}, _from, {:dedupe, applied} = state) do
      if :lists.member(id, applied),
        do: {:reply, :ok, state},
        else: {:reply, :ok, {:dedupe, [id | applied]}}
    end
  end

  # Sends each request, and once more if the first call timed out: the
  # caller cannot know whether the ledger applied it. Returns every id
  # it sent, repetitions included.
  def retrying_client(ledger, ids) do
    for id <- ids, sent <- ask(ledger, id), do: sent
  end

  defp ask(ledger, id) do
    try do
      :ok = GenServer.call(ledger, {:apply, id}, 50)
      [id]
    catch
      :exit, {:timeout, _} ->
        :ok = GenServer.call(ledger, {:apply, id}, :infinity)
        [id, id]
    end
  end

  def applied(view) do
    case view.state.ledger do
      nil -> []
      {_mode, applied} -> applied
    end
  end

  def sent(view) do
    case Map.get(view.result, :client) do
      {:ok, ids} -> ids
      _ -> []
    end
  end

  # for cover_finally: some run asked again, the timeout came
  def retried(view), do: length(sent(view)) > 2

  ## An acknowledgement before the write is durable

  defmodule Durable do
    @moduledoc false
    use GenServer

    # The disk is an Agent that outlives the server. init/1 loads what
    # is on it: a server started again knows only what was written.
    def init({mode, disk}), do: {:ok, {mode, disk, Agent.get(disk, & &1)}}

    # :ack_first answers and then writes; :store_first writes and then
    # answers. A kill in between loses an acknowledged write only in
    # the first.
    def handle_call({:write, id}, from, {:ack_first, disk, kept}) do
      GenServer.reply(from, :ok)
      Agent.update(disk, fn ids -> [id | ids] end)
      {:noreply, {:ack_first, disk, [id | kept]}}
    end

    def handle_call({:write, id}, _from, {:store_first, disk, kept}) do
      Agent.update(disk, fn ids -> [id | ids] end)
      {:reply, :ok, {:store_first, disk, [id | kept]}}
    end

    def handle_call(:contents, _from, {_mode, _disk, kept} = state),
      do: {:reply, kept, state}
  end

  # Starts the disk and the server, writes one id while another process
  # kills the server, then starts the server again from the disk and
  # asks it what it has. Returns {acknowledged ids, what the restarted
  # server holds}.
  def crash_and_recover(mode) do
    {:ok, disk} = Agent.start(fn -> [] end)
    {:ok, server} = GenServer.start(Durable, {mode, disk})
    me = self()

    spawn(fn ->
      Process.exit(server, :kill)
      send(me, :killed)
    end)

    acknowledged =
      try do
        :ok = GenServer.call(server, {:write, :w1})
        [:w1]
      catch
        :exit, _ -> []
      end

    receive do: (:killed -> :ok)
    {:ok, again} = GenServer.start(Durable, {mode, disk})
    {acknowledged, GenServer.call(again, :contents)}
  end

  def acknowledged(view) do
    {:ok, {ids, _}} = view.result.writer
    ids
  end

  def recovered(view) do
    {:ok, {_, ids}} = view.result.writer
    ids
  end

  # for cover_finally: some run had the write acknowledged
  def was_acknowledged(view), do: acknowledged(view) != []

  ## Two owners of one resource with fencing tokens

  defmodule Lock do
    @moduledoc false
    use GenServer

    # Each acquire is a new lease with a larger token: the one before
    # has expired, whether its holder knows it or not.
    def init(_), do: {:ok, 0}
    def handle_call(:acquire, _from, n), do: {:reply, n + 1, n + 1}
  end

  defmodule Store do
    @moduledoc false
    use GenServer

    # The writes it accepted, newest first, as {resource, token, fence
    # recorded at acceptance}. :checked refuses a token below the
    # largest one it has accepted for the resource; :unchecked keeps
    # that fence but does not enforce it; :trusting enforces nothing
    # and records the writer's own token as the fence.
    def init(mode), do: {:ok, {mode, %{}, []}}

    def handle_call({:write, res, token}, _from, {mode, fences, log}) do
      fence = Map.get(fences, res, 0)

      cond do
        mode == :checked and token < fence ->
          {:reply, :stale, {mode, fences, log}}

        mode == :trusting ->
          {:reply, :ok, {mode, fences, [{res, token, token} | log]}}

        true ->
          {:reply, :ok,
           {mode, Map.put(fences, res, max(fence, token)), [{res, token, fence} | log]}}
      end
    end
  end

  # A would-be owner: takes a lease, then writes the resource with its
  # token. Two of them run at once; the one with the older lease can
  # write after the newer one.
  def owner(lock, store, res) do
    token = GenServer.call(lock, :acquire)
    GenServer.call(store, {:write, res, token})
  end

  def log(view) do
    case view.state.store do
      nil -> []
      {_mode, _fences, log} -> :lists.reverse(log)
    end
  end

  # for fenced_writes/1: {token, fence at acceptance}
  def accepted(view), do: for({_res, token, fence} <- log(view), do: {token, fence})

  # for the stronger law: {resource, token} in acceptance order
  def tokens(view), do: for({res, token, _fence} <- log(view), do: {res, token})
end
