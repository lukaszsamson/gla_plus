# Registry, :pg and the locks of :global, as the model has them
# (GlaPlus.Models): each function's result on the BEAM is the expected one.
defmodule Fix.Mod.Srv do
  use GenServer

  def start_link({name, n}), do: GenServer.start_link(__MODULE__, n, name: name)
  def init(n), do: {:ok, n}
  def handle_call(:get, _from, n), do: {:reply, n, n}
  def handle_cast(:crash, _n), do: exit(:crashed)
end

defmodule Fix.Mod do
  alias Fix.Mod.Srv

  defp via(key), do: {:via, Registry, {Fix.Mod.Reg, key}}

  def registry do
    {:ok, _} = Registry.start_link(keys: :unique, name: Fix.Mod.Reg)
    {:ok, _} = Registry.register(Fix.Mod.Reg, :a, 1)
    again = Registry.register(Fix.Mod.Reg, :a, 2)
    me = self()

    {Registry.lookup(Fix.Mod.Reg, :a) == [{me, 1}], again == {:error, {:already_registered, me}},
     Registry.lookup(Fix.Mod.Reg, :none), Registry.keys(Fix.Mod.Reg, me),
     Registry.update_value(Fix.Mod.Reg, :a, &(&1 + 10)), Registry.count(Fix.Mod.Reg),
     Registry.unregister(Fix.Mod.Reg, :a), Registry.lookup(Fix.Mod.Reg, :a)}
  end

  # an entry is gone when its process is
  def registry_down do
    {:ok, _} = Registry.start_link(keys: :unique, name: Fix.Mod.Reg)
    me = self()

    pid =
      spawn(fn ->
        {:ok, _} = Registry.register(Fix.Mod.Reg, :k, :v)
        send(me, :registered)

        receive do
          :go -> :ok
        end
      end)

    ref = Process.monitor(pid)

    receive do
      :registered ->
        before = Registry.lookup(Fix.Mod.Reg, :k) == [{pid, :v}]
        send(pid, :go)

        receive do
          {:DOWN, ^ref, _, _, _} -> {before, Registry.lookup(Fix.Mod.Reg, :k)}
        end
    end
  end

  def duplicate do
    {:ok, _} = Registry.start_link(keys: :duplicate, name: Fix.Mod.Reg)
    me = self()
    {:ok, _} = Registry.register(Fix.Mod.Reg, :topic, :x)

    pid =
      spawn(fn ->
        {:ok, _} = Registry.register(Fix.Mod.Reg, :topic, :y)
        send(me, :registered)
        receive(do: (:never -> :ok))
      end)

    receive do
      :registered ->
        Registry.dispatch(Fix.Mod.Reg, :topic, fn entries ->
          for {p, v} <- entries, do: send(me, {:got, p == pid, v})
        end)

        a = receive(do: ({:got, false, v} -> v))
        b = receive(do: ({:got, true, v} -> v))
        {a, b, length(Registry.lookup(Fix.Mod.Reg, :topic))}
    end
  end

  # a server under a supervisor, named through the registry, found by key
  def via_name do
    children = [{Registry, keys: :unique, name: Fix.Mod.Reg}, {Srv, {via(:one), 7}}]
    {:ok, _sup} = Supervisor.start_link(children, strategy: :one_for_one)
    [{pid, nil}] = Registry.lookup(Fix.Mod.Reg, :one)

    {GenServer.call(via(:one), :get), GenServer.whereis(via(:one)) == pid,
     GenServer.whereis(via(:two)),
     Srv.start_link({via(:one), 8}) == {:error, {:already_started, pid}}}
  end

  def via_noproc do
    {:ok, _} = Registry.start_link(keys: :unique, name: Fix.Mod.Reg)

    try do
      GenServer.call(via(:nobody), :get)
    catch
      :exit, {:noproc, _} -> :noproc
    end
  end

  def pg do
    {:ok, _} = :pg.start_link(:scope)
    me = self()
    :ok = :pg.join(:scope, :g, me)

    pid =
      spawn(fn ->
        :ok = :pg.join(:scope, :g, self())
        send(me, :joined)

        receive do
          :go -> :ok
        end
      end)

    ref = Process.monitor(pid)

    receive do
      :joined ->
        both = Enum.sort(:pg.get_members(:scope, :g)) == Enum.sort([me, pid])
        send(pid, :go)

        receive do
          {:DOWN, ^ref, _, _, _} ->
            # (the scope learns of the death by a monitor of its own, some
            # time later: the dead member may still be listed here)
            {both, :pg.get_members(:scope, :g) == [me], :pg.which_groups(:scope),
             :pg.leave(:scope, :g, me), :pg.leave(:scope, :g, me),
             :pg.get_members(:scope, :g) -- [pid]}
        end
    end
  end

  def global_lock do
    me = self()
    a = :global.set_lock({:res, me}, [node()], 0)
    again = :global.set_lock({:res, me}, [node()], 0)

    pid =
      spawn(fn ->
        send(me, {:other, :global.set_lock({:res, self()}, [node()], 0)})
      end)

    receive do
      {:other, refused} ->
        true = :global.del_lock({:res, me}, [node()])
        _ = pid
        {a, again, refused, :global.set_lock({:res, :somebody_else}, [node()], 0)}
    end
  end
end
