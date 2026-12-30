# The options of a start, one list after the other, and other option lists
# with an entry more than once (step 210). Every call is run on the BEAM too.
defmodule Fix.StartOptions.Server do
  use GenServer

  def init({:slow, arg}) do
    Process.sleep(100)
    {:ok, arg}
  end

  def init(arg), do: {:ok, arg}
  def handle_call(:get, _from, state), do: {:reply, state, state}
end

defmodule Fix.StartOptions.Machine do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(arg), do: {:ok, :on, arg}
  def handle_event({:call, from}, :get, _, data), do: {:keep_state_and_data, {:reply, from, data}}
end

defmodule Fix.StartOptions do
  alias Fix.StartOptions.{Machine, Server}

  defp caught(fun) do
    fun.()
  rescue
    e -> {:raised, e.__struct__}
  end

  defp asked({:ok, pid}), do: {:ok, GenServer.call(pid, :get, :infinity), linked?(pid)}
  defp asked(other), do: other

  defp linked?(pid) do
    {:links, links} = Process.info(self(), :links)
    pid in links
  end

  # ---- a start with these options
  def start(options), do: caught(fn -> asked(GenServer.start(Server, 1, options)) end)
  def start_link(options), do: caught(fn -> asked(GenServer.start_link(Server, 1, options)) end)
  def erlang(options), do: caught(fn -> asked(:gen_server.start_link(Server, 1, options)) end)

  def erlang_named(options),
    do: caught(fn -> asked(:gen_server.start_link({:local, :so_erlang}, Server, 1, options)) end)

  def statem(options), do: caught(fn -> asked(:gen_statem.start_link(Machine, 1, options)) end)

  def agent(options) do
    caught(fn ->
      {:ok, pid} = Agent.start_link(fn -> 1 end, options)
      Agent.get(pid, & &1)
    end)
  end

  def dynamic(options) do
    caught(fn ->
      {:ok, pid} = DynamicSupervisor.start_link([strategy: :one_for_one] ++ options)
      DynamicSupervisor.which_children(pid)
    end)
  end

  # the reason as :error has it, not the exception
  def raw(options) do
    GenServer.start(Server, 1, options)
  catch
    kind, reason -> {kind, reason}
  end

  def slow(options), do: caught(fn -> asked(GenServer.start(Server, {:slow, 1}, options)) end)
  def infinity_first, do: slow(timeout: :infinity, timeout: 0)
  def zero_first, do: slow(timeout: 0, timeout: :infinity)
  def zero, do: slow(timeout: 0)

  # ---- the names the process has
  def names(options) do
    {:ok, pid} = GenServer.start_link(Server, 1, options)
    named(pid)
  end

  defp named(pid), do: for(n <- [:so_a, :so_b], do: Process.whereis(n) == pid)

  # (a name that is taken is found before the options are read)
  def taken(options) do
    {:ok, pid} = GenServer.start_link(Server, 1, name: :so_a)
    {:error, {:already_started, other}} = GenServer.start_link(Server, 1, options)
    other == pid
  end

  # ---- a child
  def child(options) do
    child = %{id: :a, start: {GenServer, :start_link, [Server, 1, options]}}
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)

    case DynamicSupervisor.start_child(sup, child) do
      {:ok, pid} -> {:ok, GenServer.call(pid, :get)}
      {:error, {reason, stack}} when is_list(stack) -> {:error, reason}
    end
  end

  # (:supervisor catches what the start raises)
  def static_child(options) do
    Process.flag(:trap_exit, true)
    child = %{id: :a, start: {GenServer, :start_link, [Server, 1, options]}}

    case Supervisor.start_link([child], strategy: :one_for_one) do
      {:ok, _} ->
        :ok

      {:error, {:shutdown, {:failed_to_start_child, :a, {:EXIT, {reason, _}}}}} ->
        {:error, reason}
    end
  end

  # ---- options that Elixir looks up
  def agent_names(options) do
    {:ok, pid} = Agent.start_link(fn -> 1 end, options)
    named(pid)
  end

  def supervisor_names(options) do
    {:ok, pid} = Supervisor.start_link([], options)
    named(pid)
  end

  def dynamic_names(options) do
    {:ok, pid} = DynamicSupervisor.start_link(options)
    child = %{id: :a, start: {GenServer, :start_link, [Server, 1]}}
    {named(pid), started(DynamicSupervisor.start_child(pid, child))}
  end

  def task_names(options) do
    {:ok, pid} = Task.Supervisor.start_link(options)
    {named(pid), started(Task.Supervisor.start_child(pid, fn -> :ok end))}
  end

  defp started({:ok, _}), do: :ok
  defp started(other), do: other

  def registry_names(options) do
    {:ok, pid} = Registry.start_link(options)
    {named(pid), Registry.count(options[:name])}
  end

  # ---- timers
  def timer(time, options) do
    ref = Process.send_after(self(), :late, time, options)

    receive do
      :late -> :came
    after
      500 ->
        Process.cancel_timer(ref)
        :not_yet
    end
  catch
    kind, reason -> {kind, reason}
  end

  def erlang_timer(options) do
    is_reference(:erlang.start_timer(0, self(), :late, options))
  catch
    kind, reason -> {kind, reason}
  end

  def cancelled(options) do
    ref = Process.send_after(self(), :late, 60_000)
    left = :erlang.cancel_timer(ref, options)

    told =
      receive do
        {:cancel_timer, ^ref, _} -> true
      after
        500 -> false
      end

    {is_integer(left), told}
  end

  # ---- tables, counters
  def table(options) do
    t = :ets.new(:so_table, options)
    {:ets.info(t, :type), :ets.info(t, :protection), :ets.info(t, :keypos)}
  catch
    kind, reason -> {kind, reason}
  end

  def set(options) do
    t = :ets.new(:so_table, [])
    {:ets.setopts(t, options), :ets.info(t, :protection)}
  catch
    kind, reason -> {kind, reason}
  end

  def counters(options) do
    :counters.get(:counters.new(1, options), 1)
  catch
    kind, reason -> {kind, reason}
  end
end
