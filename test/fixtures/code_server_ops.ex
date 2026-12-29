defmodule Fix.CodeServerOps do
  # ets:whereis/1 and erlang:module_loaded/1, as code_server.erl and code.erl
  # use them. A reference is not returned (it differs in every run), only
  # what is done with it.
  use GenServer

  # as code_server:init/3 does
  def by_reference do
    db = :ets.whereis(:ets.new(:cso_db, [:named_table, :protected]))
    true = :ets.insert(db, [{:a, 1}, {{:sticky, :a}, true}])
    true = :ets.insert(:cso_db, {:b, 2})

    {is_reference(db), is_atom(db), :ets.lookup(db, :a), :ets.lookup(db, :b),
     :ets.lookup(:cso_db, {:sticky, :a}), :ets.member(db, :c), :ets.info(db, :size),
     :ets.info(db, :name), :ets.info(db, :named_table), db == :ets.info(:cso_db, :id),
     db == :ets.whereis(:cso_db)}
  end

  # What comes back from the other operations: a continuation of select/3,
  # and the table in the message of give_away/3.
  def handed_on do
    db = :ets.whereis(:ets.new(:cso_db, [:named_table, :ordered_set]))
    true = :ets.insert(db, [{1, :a}, {2, :b}, {3, :c}])
    spec = [{{:"$1", :_}, [], [:"$1"]}]
    {[1], more} = :ets.select(db, spec, 1)
    {[2], more} = :ets.select(more)
    true = :ets.delete(:cso_db, 1)
    {[3], _} = :ets.select(more)
    rest = {:ets.first(db), :ets.next(db, 2), :ets.select(db, spec)}
    me = self()

    to =
      spawn(fn ->
        receive do
          {:"ETS-TRANSFER", table, _, :data} -> send(me, {:got, table})
        end

        receive do: (:never -> :ok)
      end)

    true = :ets.give_away(db, to, :data)
    {rest, receive(do: ({:got, table} -> table))}
  end

  # No table of that name: never made, made without :named_table, deleted.
  # The reference of a table that is gone is not one of the next table with
  # its name.
  def no_table do
    never = :ets.whereis(:cso_none)
    unnamed = :ets.new(:cso_plain, [])
    plain = :ets.whereis(:cso_plain)
    :ets.new(:cso_db, [:named_table])
    old = :ets.whereis(:cso_db)
    true = :ets.delete(old)
    gone = {:ets.whereis(:cso_db), bad(fn -> :ets.lookup(old, :a) end), :ets.info(old)}
    :ets.new(:cso_db, [:named_table])
    new = :ets.whereis(:cso_db)
    again = {old == new, bad(fn -> :ets.insert(old, {:a, 1}) end), :ets.insert(new, {:a, 1})}
    {never, plain, bad(fn -> :ets.whereis(unnamed) end), gone, again}
  end

  def no_name do
    for x <- [1, "cso_db", {:cso_db, node()}, make_ref()], do: bad(fn -> :ets.whereis(x) end)
  end

  # The table of another process. Without shared_ets this stops the check.
  def init(_) do
    :ets.new(:cso_shared, [:named_table, :protected])
    :ets.insert(:cso_shared, {:k, 1})
    {:ok, nil}
  end

  def handle_call(:ping, _from, s), do: {:reply, :pong, s}
  def handle_cast(:stop, s), do: {:stop, :normal, s}

  def of_another do
    {:ok, pid} = GenServer.start(__MODULE__, nil)
    look(pid)
  end

  def look(server) do
    :pong = GenServer.call(server, :ping)
    t = :ets.whereis(:cso_shared)
    {is_reference(t), :ets.lookup(t, :k), bad(fn -> :ets.insert(t, {:k, 2}) end)}
  end

  # The owner ends between or after the two: the name is there or not, and
  # a reference that was there can be of no table any more.
  def race do
    {:ok, pid} = GenServer.start(__MODULE__, nil)
    GenServer.cast(pid, :stop)

    case :ets.whereis(:cso_shared) do
      :undefined -> :undefined
      t -> bad(fn -> :ets.lookup(t, :k) end)
    end
  end

  def loaded do
    others = for mod <- [__MODULE__, :lists, GenServer, :erlang], do: :erlang.module_loaded(mod)
    {:erlang.module_loaded(__MODULE__), others}
  end

  def loaded_no_atom do
    for x <- [1, "lists", {:lists}], do: bad(fn -> :erlang.module_loaded(x) end)
  end

  def loaded_unknown, do: :erlang.module_loaded(:cso_no_such_module)

  defp bad(fun) do
    fun.()
  rescue
    ArgumentError -> :badarg
  end
end
