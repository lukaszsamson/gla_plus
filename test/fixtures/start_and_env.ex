# Options of a start that OTP passes over, a child whose start is
# GenServer.start_link itself, the application environment and phash2 of
# constants (step 209). Every function is run on the BEAM too.
defmodule Fix.StartAndEnv.Server do
  use GenServer
  def init(arg), do: {:ok, arg}
  def handle_call(:get, _from, state), do: {:reply, state, state}
end

defmodule Fix.StartAndEnv.Machine do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(arg), do: {:ok, :on, arg}
  def handle_event({:call, from}, :get, _, data), do: {:keep_state_and_data, {:reply, from, data}}
end

defmodule Fix.StartAndEnv do
  alias Fix.StartAndEnv.{Machine, Server}

  # ---- options
  defp asked({:ok, pid}), do: {:ok, GenServer.call(pid, :get)}

  def pairs, do: asked(GenServer.start_link(Server, 1, shutdown: :infinity, type: :worker))
  def others, do: asked(GenServer.start(Server, 1, [:debug, 7, {}, {:a, :b, :c}, {"x", 1}]))

  def beside_a_name do
    {:ok, pid} = GenServer.start_link(Server, 1, name: :sae_named, shutdown: 5)
    Process.whereis(:sae_named) == pid
  end

  # (a name among the options is GenServer's: gen passes over it)
  def erlang_name do
    {:ok, pid} = :gen_server.start_link(Server, 1, name: :sae_no_name)
    {Process.whereis(:sae_no_name), GenServer.call(pid, :get)}
  end

  def erlang_two_names do
    {:ok, pid} = :gen_server.start_link({:local, :sae_first}, Server, 1, name: :sae_second)
    {Process.whereis(:sae_first) == pid, Process.whereis(:sae_second)}
  end

  def statem do
    {:ok, pid} = :gen_statem.start_link(Machine, 2, shutdown: 5, name: :sae_no_name)
    {Process.whereis(:sae_no_name), :gen_statem.call(pid, :get)}
  end

  # (the check stops at these)
  def hibernate_after, do: asked(GenServer.start(Server, 1, hibernate_after: 1000))
  def debug, do: asked(GenServer.start(Server, 1, debug: []))
  def name_and_atom, do: GenServer.start(Server, 1, [:odd, name: :sae_named])

  # ---- children
  defp children(starts),
    do: for({id, start} <- starts, do: %{id: id, start: start})

  def child do
    [a: {GenServer, :start_link, [Server, 1]}, b: {:gen_server, :start_link, [Server, 2, []]}]
    |> children()
    |> supervise()
  end

  def named_child do
    supervise(children(a: {GenServer, :start_link, [Server, 1, [name: :sae_child]]}))
    GenServer.call(:sae_child, :get)
  end

  defp supervise(children) do
    {:ok, sup} = Supervisor.start_link(children, strategy: :one_for_one)
    Enum.sort(for {id, pid, _, _} <- Supervisor.which_children(sup), do: {id, value(pid)})
  end

  defp value(pid), do: GenServer.call(pid, :get)

  def dynamic_child do
    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)
    spec = %{id: :a, start: {GenServer, :start_link, [Server, 3]}}
    {:ok, pid} = DynamicSupervisor.start_child(sup, spec)
    {value(pid), length(DynamicSupervisor.which_children(sup))}
  end

  def restarted do
    [child] = children(a: {GenServer, :start_link, [Server, 1]})
    {:ok, sup} = Supervisor.start_link([child], strategy: :one_for_one)
    [{:a, old, _, _}] = Supervisor.which_children(sup)
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    receive do: ({:DOWN, ^ref, _, _, :killed} -> :ok)
    [{:a, new, _, _}] = Supervisor.which_children(sup)
    {is_pid(new), new != old, value(new)}
  end

  # ---- the application environment
  @app :gla_step209

  def env do
    {Application.get_env(@app, :limit), Application.get_env(@app, :limit, 1),
     Application.get_env(@app, :none), Application.get_env(@app, :other, :mine),
     Application.fetch_env(@app, :limit), Application.fetch_env!(@app, :nested),
     Application.fetch_env(@app, :other)}
  end

  def erlang_env do
    {:application.get_env(@app, :limit), :application.get_env(@app, :other),
     :application.get_env(@app, :none), :application.get_env(@app, :other, 3),
     :application.get_env("no atom", :other)}
  end

  def computed_env do
    for key <- [:limit, :none, :other], do: {key, Application.get_env(@app, key, :default)}
  end

  def defaults,
    do: {Application.get_env(:gla_no_app, :a, 1), Application.fetch_env(:gla_no_app, :b)}

  def missing_env, do: Application.fetch_env!(@app, :other)
  def put_env, do: Application.put_env(@app, :limit, 1)

  # ---- hashes
  def constants do
    {:erlang.phash2({:a, 1}, 1024), :erlang.phash2(~c"abc", 7), :erlang.phash2(%{a: 1}),
     :erlang.phash2("x", 4_294_967_296), :erlang.phash2(:a, 1)}
  end

  def computed, do: :erlang.phash2(self(), 16)
end
