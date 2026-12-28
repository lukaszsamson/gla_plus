# Names {:via, module, name}, of Registry and of other modules
# (test/step206_via_test.exs).
defmodule Fix.Via do
  defmodule Server do
    use GenServer
    def start_link(name), do: GenServer.start_link(__MODULE__, 1, name: name)
    def init(x), do: {:ok, x}
    def handle_call(:get, _from, x), do: {:reply, x, x}
    def handle_cast({:put, x}, _), do: {:noreply, x}
  end

  defmodule Machine do
    @behaviour :gen_statem
    def callback_mode, do: :handle_event_function
    def init(x), do: {:ok, :on, x}

    def handle_event({:call, from}, :get, :on, x), do: {:keep_state_and_data, [{:reply, from, x}]}
    def handle_event(:cast, {:put, x}, :on, _), do: {:keep_state, x}
  end

  # A module that names processes: one name, which is an atom's
  defmodule Names do
    def whereis_name(:it), do: Process.whereis(:gla_via_it) || :undefined

    def register_name(:it, pid),
      do: if(Process.register(pid, :gla_via_it), do: :yes, else: :no)

    def unregister_name(:it), do: Process.unregister(:gla_via_it)
    def send(:it, msg), do: Kernel.send(:gla_via_it, msg)
  end

  @it {:via, Names, :it}
  @reg {:via, Registry, {Fix.Via.Reg, :it}}

  # ---- one use of a name of Names each; the server has an atom's name

  defp served(fun, mod \\ Server) do
    {:ok, pid} = start(mod)
    answer = fun.()
    if Process.alive?(pid), do: :gen_server.stop(pid)
    answer
  end

  defp start(Server), do: GenServer.start(Server, 1, name: :gla_via_it)
  defp start(Machine), do: :gen_statem.start({:local, :gla_via_it}, Machine, 1, [])

  def call, do: served(fn -> GenServer.call(@it, :get, :infinity) end)
  def erl_call, do: served(fn -> :gen_server.call(@it, :get, :infinity) end)

  def cast do
    served(fn ->
      {GenServer.cast(@it, {:put, 2}), GenServer.call(:gla_via_it, :get, :infinity)}
    end)
  end

  def erl_cast do
    served(fn ->
      {:gen_server.cast(@it, {:put, 2}), GenServer.call(:gla_via_it, :get, :infinity)}
    end)
  end

  def whereis, do: served(fn -> is_pid(GenServer.whereis(@it)) end)

  # (in a closure that runs inside one step)
  def whereis_each do
    served(fn -> Enum.map([@it, :gla_via_it], fn name -> is_pid(GenServer.whereis(name)) end) end)
  end

  def stop, do: served(fn -> {GenServer.stop(@it), Process.whereis(:gla_via_it)} end)
  def erl_stop, do: served(fn -> {:gen_server.stop(@it), Process.whereis(:gla_via_it)} end)
  # (sys.erl and gen.erl run from their source and ask the module)
  def get_state, do: served(fn -> :sys.get_state(@it, :infinity) end)

  def terminate do
    {:ok, pid} = start(Server)
    ref = Process.monitor(pid)
    :ok = :sys.terminate(@it, :normal, :infinity)
    receive do: ({:DOWN, ^ref, _, _, why} -> why)
  end

  def sm_call, do: served(fn -> :gen_statem.call(@it, :get, :infinity) end, Machine)

  def sm_cast do
    served(
      fn ->
        {:gen_statem.cast(@it, {:put, 2}), :gen_statem.call(:gla_via_it, :get, :infinity)}
      end,
      Machine
    )
  end

  def sm_stop,
    do: served(fn -> {:gen_statem.stop(@it), Process.whereis(:gla_via_it)} end, Machine)

  # a server that is started with such a name

  defp named({:ok, pid}) do
    seen = Process.whereis(:gla_via_it) == pid
    :gen_server.stop(pid)
    seen
  end

  def start_link, do: named(GenServer.start_link(Server, 1, name: @it))
  def erl_start, do: named(:gen_server.start(@it, Server, 1, []))
  def sm_start, do: named(:gen_statem.start_link(@it, Machine, 1, []))
  def agent, do: named(Agent.start_link(fn -> 1 end, name: @it))
  def supervisor, do: named(Supervisor.start_link([], strategy: :one_for_one, name: @it))

  def child do
    {:ok, sup} =
      Supervisor.start_link(
        [%{id: :c, start: {Server, :start_link, [@it]}}],
        strategy: :one_for_one
      )

    seen = is_pid(Process.whereis(:gla_via_it))
    :ok = Supervisor.stop(sup)
    seen
  end

  # the module is one of OTP's, or of Elixir's

  def global do
    {:ok, pid} = GenServer.start(Server, 1, name: {:global, :gla_via_g})
    answer = GenServer.call({:via, :global, :gla_via_g}, :get, :infinity)
    :ok = GenServer.stop(pid)
    answer
  end

  # (campaigns/partitions says what a scenario needs for the supervisor
  # itself; here nobody has started it, and PartitionSupervisor exits)
  def partitions do
    GenServer.call({:via, PartitionSupervisor, {Fix.Via.Parts, 0}}, :get, :infinity)
  catch
    :exit, {_, {PartitionSupervisor, :partitions, _}} -> :not_started
  end

  # a name of Registry that Registry has no clause for

  def odd_key do
    GenServer.whereis({:via, Registry, :it})
  rescue
    FunctionClauseError -> :no_clause
  end

  # ---- names of Registry

  def registry do
    {:ok, reg} = Registry.start_link(keys: :unique, name: Fix.Via.Reg)
    nobody = {GenServer.whereis(@reg), noproc(fn -> GenServer.call(@reg, :get, :infinity) end)}
    dropped = GenServer.cast(@reg, {:put, 5})
    {:ok, pid} = GenServer.start_link(Server, 1, name: @reg)
    again = GenServer.start_link(Server, 2, name: @reg) == {:error, {:already_started, pid}}
    :ok = GenServer.cast(@reg, {:put, 3})
    seen = {GenServer.call(@reg, :get, :infinity), GenServer.whereis(@reg) == pid}
    :ok = GenServer.stop(@reg)
    :ok = Supervisor.stop(reg)
    {nobody, dropped, again, seen}
  end

  defp noproc(fun) do
    fun.()
  catch
    :exit, {why, _} -> why
  end
end
