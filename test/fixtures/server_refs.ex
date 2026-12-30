# What the functions that take a server do with a term that names none
# (step 214, test/step214_calls_test.exs). Every function runs on the BEAM
# too, on one node or on two (test/step214_nodes_test.exs).
defmodule Fix.ServerRefs do
  defmodule Server do
    use GenServer
    def init(x), do: {:ok, x}
    def handle_call(_, _from, x), do: {:reply, x, x}
    def handle_cast(_, x), do: {:noreply, x}
    def handle_info(:end, x), do: {:stop, :normal, x}
  end

  @name :s214_name
  @nowhere :"nowhere@127.0.0.1"

  # A function of one argument, a server, for each way to use one.
  def op(:whereis, s), do: GenServer.whereis(s)
  def op(:whereis_closure, s), do: Enum.map([s], fn s -> GenServer.whereis(s) end)
  def op(:call, s), do: GenServer.call(s, :get)
  def op(:erl_call, s), do: :gen_server.call(s, :get)
  def op(:erl_call_infinity, s), do: :gen_server.call(s, :get, :infinity)
  def op(:sm_call, s), do: :gen_statem.call(s, :get)
  def op(:sm_call_clean, s), do: :gen_statem.call(s, :get, {:clean_timeout, 5000})
  def op(:cast, s), do: GenServer.cast(s, :hi)
  def op(:erl_cast, s), do: :gen_server.cast(s, :hi)
  def op(:sm_cast, s), do: :gen_statem.cast(s, :hi)
  def op(:stop, s), do: GenServer.stop(s)
  def op(:stop_time, s), do: GenServer.stop(s, :normal, 5000)
  def op(:erl_stop, s), do: :gen_server.stop(s)
  def op(:erl_stop_time, s), do: :gen_server.stop(s, :normal, 5000)
  def op(:sm_stop, s), do: :gen_statem.stop(s)
  def op(:terminate, s), do: :sys.terminate(s, :normal)
  def op(:terminate_infinity, s), do: :sys.terminate(s, :normal, :infinity)
  def op(:get_state, s), do: :sys.get_state(s)
  def op(:request, s), do: :gen_server.wait_response(:gen_server.send_request(s, :get), :infinity)
  def op(:agent_get, s), do: Agent.get(s, & &1)
  def op(:agent_update, s), do: Agent.update(s, & &1)
  def op(:agent_cast, s), do: Agent.cast(s, & &1)
  def op(:agent_stop, s), do: Agent.stop(s)
  def op(:supervisor_children, s), do: Supervisor.which_children(s)
  def op(:supervisor_stop, s), do: Supervisor.stop(s)
  def op(:dynamic_children, s), do: DynamicSupervisor.which_children(s)

  def ops do
    [
      :whereis,
      :whereis_closure,
      :call,
      :erl_call,
      :erl_call_infinity,
      :sm_call,
      :sm_call_clean,
      :cast,
      :erl_cast,
      :sm_cast,
      :stop,
      :stop_time,
      :erl_stop,
      :erl_stop_time,
      :sm_stop,
      :terminate,
      :terminate_infinity,
      :get_state,
      :request,
      :agent_get,
      :agent_update,
      :agent_cast,
      :agent_stop,
      :supervisor_children,
      :supervisor_stop,
      :dynamic_children
    ]
  end

  def down_name do
    for op <- [:erl_stop, :sm_stop, :terminate_infinity],
        do: out(nil, fn -> op(op, {:down, node()}) end)
  end

  # What is given for a server. Those of the first list name none (or one
  # that is not there); the server is alive all the time.
  def refs do
    [
      :ok_pid,
      :string,
      :integer,
      :list,
      :map,
      :ref,
      :pair,
      :tuple4,
      :empty,
      :atom_and_integer,
      :string_here,
      :string_there,
      :string_unnamed,
      :nested_nobody,
      :nobody,
      nil,
      true,
      :nobody_here,
      :global_nobody,
      :there,
      :unnamed,
      :here_there
    ]
  end

  def server(:ok_pid, pid), do: {:ok, pid}
  def server(:string, _), do: "x"
  def server(:integer, _), do: 1
  def server(:list, _), do: [@name]
  def server(:map, _), do: %{}
  def server(:ref, _), do: make_ref()
  def server(:pair, pid), do: {pid, pid}
  def server(:tuple4, _), do: {:via, Registry, :x, :y}
  def server(:empty, _), do: {}
  def server(:atom_and_integer, _), do: {@name, 1}
  def server(:string_here, _), do: {"x", node()}
  def server(:string_there, _), do: {"x", @nowhere}
  def server(:string_unnamed, _), do: {"x", :nonode@nohost}
  def server(:nested_nobody, _), do: {{:global, :s214_nobody}, node()}
  def server(:nobody, _), do: :s214_nobody
  def server(nil, _), do: nil
  def server(true, _), do: true
  def server(:nobody_here, _), do: {:s214_nobody, node()}
  def server(:global_nobody, _), do: {:global, :s214_nobody}
  def server(:there, _), do: {@name, @nowhere}
  def server(:unnamed, _), do: {@name, :nonode@nohost}
  def server(:here_there, _), do: {{@name, node()}, @nowhere}
  # (these two are the server)
  def server(:pid_here, pid), do: {pid, node()}
  def server(:name_nested, _), do: {{@name, node()}, node()}
  def server(:pid, pid), do: pid
  def server(:name, _), do: @name
  def server(:name_here, _), do: {@name, node()}

  # What an operation gives for each of the terms.
  def all(op) do
    {:ok, pid} = GenServer.start(Server, :state, name: @name)
    got = for ref <- refs(), do: {ref, out(pid, fn -> op(op, server(ref, pid)) end)}
    stop(pid)
    got
  end

  # ... and for one that it may stop
  def one(op, ref) do
    {:ok, pid} = GenServer.start(Server, :state, name: @name)
    got = out(pid, fn -> op(op, server(ref, pid)) end)
    stop(pid)
    got
  end

  # ... on one of two nodes: a server here, and none of that name there
  def far(op, other) do
    Process.put(:there, node(other))
    {:ok, pid} = GenServer.start(Server, :state, name: @name)

    got =
      for ref <- far_refs() ++ (refs() -- [:unnamed]),
          do: {ref, out(pid, fn -> op(op, far_server(ref, pid, other)) end)}

    stop(pid)
    send(other, :end)
    got
  end

  # {name, :nonode@nohost} on a node that has another name
  def far_unnamed(op, other) do
    got = out(nil, fn -> op(op, {@name, :nonode@nohost}) end)
    send(other, :end)
    got
  end

  def idle(_other), do: receive(do: (:end -> :ok))

  def far_refs, do: [:far_string, :far_nobody, :far_nested, :far_pid]

  defp far_server(:far_string, _, other), do: {"x", node(other)}
  defp far_server(:far_nobody, _, other), do: {:s214_nobody, node(other)}
  defp far_server(:far_nested, _, other), do: {{@name, node()}, node(other)}
  defp far_server(:far_pid, _, other), do: {other, node(other)}
  defp far_server(ref, pid, _), do: server(ref, pid)

  defp stop(pid) do
    ref = Process.monitor(pid)
    send(pid, :end)
    receive do: ({:DOWN, ^ref, _, _, _} -> :ok)
  end

  # The result, or class and reason of an exception. The server's pid and
  # this process have names; a stack trace is no part of the comparison.
  def out(pid, fun) do
    tidy(fun.(), pid)
  catch
    kind, {{reason, stack}, mfa} when is_list(stack) -> {kind, {{reason, :stack}, tidy(mfa, pid)}}
    kind, reason -> {kind, tidy(reason, pid)}
  end

  def tidy(pid, pid), do: :server
  def tidy(me, _) when me == self(), do: :me
  def tidy(ref, _) when is_reference(ref), do: :ref
  def tidy(fun, _) when is_function(fun), do: :fun
  def tidy(t, pid) when is_tuple(t), do: List.to_tuple(tidy(Tuple.to_list(t), pid))
  def tidy([h | t], pid), do: [tidy(h, pid) | tidy(t, pid)]
  # (the names of nodes, which are others in each run)
  def tidy(nil, _), do: nil
  def tidy(here, _) when here == node(), do: :here
  def tidy(other, _), do: if(other == Process.get(:there), do: :there, else: other)
end
