# A client's checkout raises ArgumentError when the ownership proxy shuts
# down between handing the connection over and the client's first use.
#
# Run with:  elixir checkout_badarg_when_owner_exits.exs
# To use a local checkout:  DB_CONNECTION_PATH=. elixir checkout_badarg_when_owner_exits.exs
#
# The order of events is forced with :erlang.suspend_process/1; nothing
# else is changed. Seen on db_connection 6599057:
#
#   client: {:error, :badarg,
#            [{:ets, :update_element, [table, :conn, [...]]},
#             {DBConnection.Holder, :checkout_call, 5},
#             {DBConnection.Holder, :checkout, 3}]}

dependency =
  case System.get_env("DB_CONNECTION_PATH") do
    nil -> {:db_connection, "~> 2.10"}
    path -> {:db_connection, path: path}
  end

# (skipped when db_connection is already on the code path, e.g. elixir -pa)
unless Code.ensure_loaded?(DBConnection), do: Mix.install([dependency])

Logger.configure(level: :critical)
{:ok, _} = Application.ensure_all_started(:telemetry)
{:ok, _} = Application.ensure_all_started(:db_connection)

defmodule Repro.Conn do
  @behaviour DBConnection
  def connect(_), do: {:ok, :state}
  def disconnect(_, _), do: :ok
  def checkout(s), do: {:ok, s}
  def ping(s), do: {:ok, s}
  def handle_status(_, s), do: {:idle, s}
  def handle_begin(_, s), do: {:ok, :ok, s}
  def handle_commit(_, s), do: {:ok, :ok, s}
  def handle_rollback(_, s), do: {:ok, :ok, s}
  def handle_prepare(q, _, s), do: {:ok, q, s}
  def handle_execute(q, _, _, s), do: {:ok, q, :ok, s}
  def handle_close(_, _, s), do: {:ok, :ok, s}
  def handle_declare(q, _, _, s), do: {:ok, q, :cursor, s}
  def handle_fetch(_, _, _, s), do: {:halt, :ok, s}
  def handle_deallocate(_, _, _, s), do: {:ok, :ok, s}
end

wait = fn fun ->
  Enum.reduce_while(1..2000, nil, fn _, _ ->
    if fun.(), do: {:halt, :ok}, else: (Process.sleep(1); {:cont, nil})
  end)
end

{:ok, pool} =
  DBConnection.start_link(Repro.Conn,
    pool: DBConnection.Ownership,
    pool_size: 1,
    ownership_mode: :manual
  )

test = self()

# the owner of the sandbox connection
owner =
  spawn(fn ->
    :ok = DBConnection.Ownership.ownership_checkout(pool, [])
    send(test, :owned)
    receive do: (:exit -> :ok)
  end)

receive do: (:owned -> :ok)

proxy =
  Enum.find(Process.list(), fn pid ->
    match?({:dictionary, d} when is_list(d), Process.info(pid, :dictionary)) and
      Process.info(pid, :dictionary) |> elem(1) |> Keyword.get(:"$initial_call") ==
        {DBConnection.Ownership.Proxy, :init, 1}
  end)

# a client allowed to use the owner's connection
client =
  spawn(fn ->
    receive do: (:go -> :ok)

    result =
      try do
        DBConnection.run(pool, fn _conn -> :got_a_connection end)
      catch
        kind, reason ->
          {kind, reason, for({m, f, a, _} <- Enum.take(__STACKTRACE__, 3), do: {m, f, a})}
      end

    send(test, {:client, result})
  end)

:ok = DBConnection.Ownership.ownership_allow(pool, owner, client, [])

# 1. the client asks while the proxy is held back, and waits for the answer
true = :erlang.suspend_process(proxy)
send(client, :go)
wait.(fn -> Process.info(client, :current_function) == {:current_function, {DBConnection.Holder, :checkout_call, 5}} end)
true = :erlang.suspend_process(client)

# 2. the proxy hands the connection (an ETS table) to the client ...
true = :erlang.resume_process(proxy)
wait.(fn -> match?(%{client: {^client, _, _}}, :sys.get_state(proxy)) end)

# 3. ... and then its owner exits: the proxy shuts down and deletes the table
ref = Process.monitor(proxy)
send(owner, :exit)
receive do: ({:DOWN, ^ref, _, _, _} -> :ok)

# 4. only now does the client take the transfer message
true = :erlang.resume_process(client)

receive do
  {:client, result} -> IO.inspect(result, label: "client")
after
  5000 -> IO.puts("client: no result")
end
