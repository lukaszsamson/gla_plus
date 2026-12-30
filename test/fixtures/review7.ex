# Review round 7: programs on which the reviews said the model and the
# BEAM disagree. Each function's result on the BEAM is the expected one.
defmodule Fix.R7.S do
  defstruct a: 1
end

defmodule Fix.R7.Srv do
  use GenServer
  def init(n), do: {:ok, n}
  def handle_call(:get, _from, n), do: {:reply, n, n}
end

defmodule Fix.R7 do
  defp rescued(fun) do
    try do
      fun.()
    rescue
      e in ArgumentError -> {:argument_error, is_binary(e.message)}
      Protocol.UndefinedError -> :no_protocol
    end
  end

  # update_value/3 is for unique registries
  def dup_update do
    {:ok, _} = Registry.start_link(keys: :duplicate, name: Fix.R7.Dup)
    {:ok, _} = Registry.register(Fix.R7.Dup, :k, 1)
    rescued(fn -> Registry.update_value(Fix.R7.Dup, :k, &(&1 + 1)) end)
  end

  # a struct is not enumerable
  def struct_enum(s \\ %Fix.R7.S{}), do: rescued(fn -> Enum.take(s, 1) end)

  # a via name of a registry that is not started, or is not unique
  def via_unstarted,
    do: rescued(fn -> GenServer.whereis({:via, Registry, {Fix.R7.None, :k}}) end)

  def via_duplicate do
    {:ok, _} = Registry.start_link(keys: :duplicate, name: Fix.R7.Dup)
    rescued(fn -> GenServer.whereis({:via, Registry, {Fix.R7.Dup, :k}}) end)
  end

  def via_call_unstarted do
    rescued(fn ->
      try do
        GenServer.call({:via, Registry, {Fix.R7.None, :k}}, :get)
      catch
        :exit, reason -> {:exit, elem(reason, 0)}
      end
    end)
  end

  # a pg scope is a gen_server: it can be stopped
  def pg_stop do
    {:ok, scope} = :pg.start_link(:r7_scope)
    Process.flag(:trap_exit, true)
    ref = Process.monitor(scope)
    r = GenServer.stop(scope)

    receive do
      {:DOWN, ^ref, _, _, reason} -> {r, reason}
    end
  end

  # a timer for a name that is registered before the timer is due
  def timer_to_name do
    Process.send_after(:r7_late, :hi, 300)
    Process.register(self(), :r7_late)

    receive do
      :hi -> :got
    after
      5000 -> :lost
    end
  end

  # two processes start the same registry
  def start_registry(peer) do
    r = Registry.start_link(keys: :unique, name: Fix.R7.Both)
    send(peer, {:mine, match?({:ok, _}, r)})

    receive do
      {:mine, other} ->
        case r do
          {:ok, _} -> {:started, other}
          {:error, {:already_started, pid}} when is_pid(pid) -> {:already, other}
        end
    end
  end

  def float_exit(v \\ 0.1) do
    if v + 0.2 != 0.3, do: exit(:not_three_tenths), else: :ok
  end
end
