defmodule Fix.PgMonitor do
  def local do
    {:ok, _} = :pg.start_link(:team)
    :ok = :pg.join(:team, :red, self())
    {all, %{red: [me]}} = :pg.monitor_scope(:team)
    {one, [^me]} = :pg.monitor(:team, :red)
    :ok = :pg.leave(:team, :red, me)
    receive do: ({^all, :leave, :red, [^me]} -> :ok)
    receive do: ({^one, :leave, :red, [^me]} -> :ok)
    :ok = :pg.join(:team, :blue, me)
    :ok = :pg.join(:team, :red, me)
    :ok = :pg.demonitor(:team, one)
    receive do: ({^all, :join, :blue, [^me]} -> :ok)
    receive do: ({^all, :join, :red, [^me]} -> :ok)
    :ok = :pg.demonitor(:team, all)

    receive do
      msg -> {:unexpected, msg}
    after
      0 -> {me == self(), :pg.demonitor(:team, one)}
    end
  end

  def watch(bob) do
    {:ok, _} = :pg.start_link(:team)
    {ref, []} = :pg.monitor(:team, :red)
    send(bob, :ready)
    receive do: ({^ref, :join, :red, [^bob]} -> send(bob, :seen))
    receive do: ({^ref, :leave, :red, [^bob]} -> :ok)
  end

  def join(_alice) do
    {:ok, _} = :pg.start_link(:team)
    receive do: (:ready -> :ok)
    :ok = :pg.join(:team, :red, self())
    receive do: (:seen -> :ok)
    :ok = :pg.leave(:team, :red, self())
  end

  def member_dies do
    {:ok, _} = :pg.start_link(:team)
    {ref, []} = :pg.monitor(:team, :red)
    member = spawn(fn -> :pg.join(:team, :red, self()) end)
    receive do: ({^ref, :join, :red, [^member]} -> :ok)
    receive do: ({^ref, :leave, :red, [^member]} -> :pg.get_members(:team, :red))
  end

  def duplicate do
    {:ok, _} = :pg.start_link(:team)
    :pg.monitor(:team, :red)
    :pg.monitor(:team, :red)
    :ok
  end
end
