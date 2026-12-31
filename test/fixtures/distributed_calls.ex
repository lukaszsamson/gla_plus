defmodule Fix.DistributedCalls.Server do
  use GenServer

  def init(state), do: {:ok, state}

  def handle_call(:where, _, state), do: {:reply, node(), state}

  def handle_call(:later, from, state) do
    GenServer.reply(from, node())
    {:noreply, state}
  end

  def handle_call({:barrier, left, right}, _, state) do
    if node() == left do
      receive do: (:go -> :ok)
    else
      send({:worker, left}, :go)
    end

    {:reply, node() == right, state}
  end

  # (answers and ends: the monitor's message follows the reply)
  def handle_call(:part, _, :leaving), do: {:stop, :normal, :bye, :leaving}
  def handle_call(:part, _, state), do: {:noreply, state}

  def handle_call({:hold, helper}, _, state) do
    send(helper, {:busy, self()})
    {:noreply, state}
  end

  def handle_call(:defer, from, _), do: {:noreply, {:deferred, from}}

  def handle_call(:cut, {caller, _}, state) do
    Node.disconnect(node(caller))
    {:reply, :done, state}
  end

  def handle_call(:wait, {caller, _}, state) do
    receive do: (:go -> :ok)
    send(caller, :done)
    {:reply, :late, state}
  end
end

defmodule Fix.DistributedCalls.Late do
  use GenServer
  def init(state), do: {:ok, state}

  # (the caller cuts the link when the request is here, and not before)
  def handle_call(:defer, from, alice) do
    send(alice, :arrived)
    {:noreply, {:deferred, from}}
  end

  def handle_info(:answer, {:deferred, from}) do
    GenServer.reply(from, :late)
    {:noreply, :answered}
  end
end

defmodule Fix.DistributedCalls do
  def not_this(view, who, value), do: view.result[who] != {:ok, value}

  def idle(_), do: :ok
  def park(_), do: receive(do: (:never -> :ok))

  def forced(_) do
    me = self()
    :erpc.call(node(), fn -> self() == me end, %{always_spawn: true})
  end

  def identify(caller, site), do: {node(), node(caller), site, self() == caller}
  def remote(bob), do: :erpc.call(node(bob), __MODULE__, :identify, [self(), node()])
  def local(_), do: :erpc.call(node(), __MODULE__, :identify, [self(), node()])
  def closure(bob), do: :erpc.call(node(bob), fn -> {node(), self() == bob} end)

  def async_request(bob) do
    me = self()

    id =
      :erpc.send_request(node(bob), fn ->
        send(me, {:worker, self()})
        receive do: (:go -> node())
      end)

    :no_response = :erpc.wait_response(id)
    receive do: ({:worker, pid} -> send(pid, :go))
    :erpc.receive_response(id)
  end

  def checked(bob) do
    id = :erpc.send_request(node(bob), __MODULE__, :identify, [self(), node()])
    :no_response = :erpc.check_response(:other, id)
    receive do: (message -> :erpc.check_response(message, id))
  end

  def stopped(bob) do
    id = :erpc.send_request(node(bob), fn -> receive do: (:never -> :ok) end)
    :ok = GlaPlus.Node.stop(node(bob))
    :erpc.receive_response(id)
  catch
    :error, {:erpc, reason} -> reason
  end

  def mixed(bob) do
    here = node()

    :erpc.multicall([here, node(bob)], fn ->
      if node() == here, do: throw(:no), else: :yes
    end)
  end

  def deadline(bob) do
    here = node()

    :erpc.multicall(
      [here, node(bob)],
      fn ->
        if node() == here, do: :yes, else: receive(do: (:never -> :ok))
      end,
      1000
    )
  end

  def twice(bob) do
    [ok: first, ok: second] = :erpc.multicall([node(bob), node(bob)], fn -> self() end)
    first != second and node(first) == node(bob) and node(second) == node(bob)
  end

  def many(bob) do
    :erpc.multicall([node(bob), node()], __MODULE__, :identify, [self(), node()])
  end

  def thrown(bob) do
    :erpc.call(node(bob), fn -> throw(:rejected) end)
  catch
    :throw, value -> value
  end

  def raised(bob) do
    :erpc.call(node(bob), fn -> :erlang.error(:broken) end)
  catch
    :error, {:exception, reason, stack} when is_list(stack) -> reason
  end

  def local_worker(_) do
    me = self()
    :erpc.call(node(), fn -> self() == me end, 5000)
  end

  def fail(bob) do
    :erpc.call(node(bob), fn -> exit(:failed) end)
  catch
    :exit, {:exception, reason} -> reason
  end

  def apart(bob) do
    true = Node.disconnect(node(bob))
    remote(bob)
  catch
    :error, {:erpc, reason} -> reason
  end

  def cut(bob) do
    site = node()
    :erpc.call(node(bob), fn -> Node.disconnect(site) end)
  catch
    :error, {:erpc, reason} -> reason
  end

  def cast(bob) do
    :ok = :erpc.cast(node(bob), __MODULE__, :report, [self()])
    receive do: ({:ran, site} -> site)
  end

  def report(pid), do: send(pid, {:ran, node()})

  def late(bob) do
    me = self()

    try do
      :erpc.call(
        node(bob),
        fn ->
          send(me, {:worker, self()})
          receive do: (:go -> send(me, :ran))
        end,
        20
      )
    catch
      :error, {:erpc, :timeout} ->
        receive do: ({:worker, pid} -> send(pid, :go))
        receive do: (:ran -> :late)
    end
  end

  def serve(alice) do
    {:ok, pid} = GenServer.start(Fix.DistributedCalls.Server, :ok, name: :worker)
    send(alice, {:ready, pid})
    :ok
  end

  def both(bob) do
    receive do: ({:ready, _} -> :ok)
    {:ok, _} = GenServer.start(Fix.DistributedCalls.Server, :ok, name: :worker)
    GenServer.multi_call([node(bob), node()], :worker, :where)
  end

  def barrier(bob) do
    receive do: ({:ready, _} -> :ok)
    {:ok, _} = GenServer.start(Fix.DistributedCalls.Server, :ok, name: :worker)
    GenServer.multi_call([node(), node(bob)], :worker, {:barrier, node(), node(bob)})
  end

  def reconnect(bob) do
    receive do: ({:ready, _} -> :ok)
    true = Node.disconnect(node(bob))
    GenServer.multi_call([node(bob)], :worker, :where)
  end

  def disconnected(bob) do
    true = Node.disconnect(node(bob))
    GenServer.multi_call([node(bob)], :worker, :where)
  end

  def partial(_bob) do
    receive do: ({:ready, _} -> :ok)
    GenServer.multi_call(:worker, :later)
  end

  def missing(bob), do: :gen_server.multi_call([node(bob)], :absent, :where)

  def timeout(bob) do
    pid = receive do: ({:ready, pid} -> pid)
    result = GenServer.multi_call([node(bob)], :worker, :wait, 20)
    send(pid, :go)
    receive do: (:done -> :ok)
    {result, GenServer.call(pid, :where)}
  end

  # ---- the worker of an :erpc call ends with exit({Ref, return, Value})

  defp hang, do: receive(do: (:stop -> :ok))

  # A process the job links to the worker: gone with a call that has a
  # worker, alive where the caller runs the job itself (a call to the
  # local node without a timeout) and after a cast (its worker ends
  # normally).
  def linked(bob, how) do
    me = self()
    there = node(bob)

    child =
      case how do
        :call ->
          :erpc.call(there, fn -> spawn_link(&hang/0) end)

        :call_timeout ->
          :erpc.call(there, fn -> spawn_link(&hang/0) end, 5000)

        :mfa ->
          :erpc.call(there, :erlang, :spawn_link, [&hang/0])

        :local ->
          :erpc.call(node(), fn -> spawn_link(&hang/0) end)

        :local_timeout ->
          :erpc.call(node(), fn -> spawn_link(&hang/0) end, 5000)

        :send_request ->
          :erpc.receive_response(:erpc.send_request(there, fn -> spawn_link(&hang/0) end))

        :multicall ->
          hd(for {:ok, pid} <- :erpc.multicall([there], fn -> spawn_link(&hang/0) end), do: pid)

        :multicall_local ->
          hd(for {:ok, pid} <- :erpc.multicall([node()], fn -> spawn_link(&hang/0) end), do: pid)

        :cast ->
          :ok = :erpc.cast(there, fn -> send(me, {:child, spawn_link(&hang/0)}) end)
          receive do: ({:child, pid} -> pid)
      end

    ref = Process.monitor(child)
    # (long where it is to go: a busy machine takes its time)
    wait = if how in [:local, :multicall_local, :cast], do: 300, else: 5000

    result =
      receive do
        {:DOWN, ^ref, _, _, _} -> :gone
      after
        wait -> :alive
      end

    Process.demonitor(ref, [:flush])
    send(child, :stop)
    result
  end

  def linked_server(bob) do
    {:ok, pid} =
      :erpc.call(node(bob), fn -> GenServer.start_link(Fix.DistributedCalls.Server, :ok) end)

    ref = Process.monitor(pid)

    receive do
      {:DOWN, ^ref, _, _, _} -> :gone
    after
      5000 -> :alive
    end
  end

  # (the program that takes the server for started: what the check finds)
  def use_linked_server(bob) do
    {:ok, pid} =
      :erpc.call(node(bob), fn -> GenServer.start_link(Fix.DistributedCalls.Server, :ok) end)

    Process.sleep(1000)
    GenServer.call(pid, :where)
  end

  defp reason({ref, kind, value}) when is_reference(ref), do: {kind, value}

  defp reason({ref, :error, value, stack}) when is_reference(ref) and is_list(stack),
    do: {:error, value}

  defp reason({{:exception, {value, stack}}, trace}) when is_list(stack) and is_list(trace),
    do: {:cast_error, value}

  defp reason(other), do: other

  # what a process that traps exits and is linked to the worker is told
  def trapped(bob, how) do
    me = self()

    job = fn ->
      worker = self()

      spawn(fn ->
        Process.flag(:trap_exit, true)
        Process.link(worker)
        send(worker, :linked)
        receive do: ({:EXIT, ^worker, why} -> send(me, {:told, reason(why)}))
      end)

      receive do: (:linked -> :ok)

      case how do
        :return -> :value
        :throw -> throw(:ball)
        :exit -> exit(:left)
        :error -> :erlang.error(:broken)
      end
    end

    result =
      try do
        :erpc.call(node(bob), job)
      catch
        :throw, value -> {:thrown, value}
        :exit, {:exception, why} -> {:exited, why}
        :error, {:exception, why, stack} when is_list(stack) -> {:raised, why}
      end

    receive do: ({:told, why} -> {result, why})
  end

  # what an ordinary monitor of a worker reads
  def watched(bob, how) do
    me = self()

    job = fn ->
      send(me, {:worker, self()})
      receive do: (:go -> if(how == :cast_error, do: :erlang.error(:broken), else: :done))
    end

    id =
      case how do
        :send_request -> :erpc.send_request(node(bob), job)
        _ -> :erpc.cast(node(bob), job)
      end

    worker = receive do: ({:worker, pid} -> pid)
    ref = Process.monitor(worker)
    send(worker, :go)
    why = receive do: ({:DOWN, ^ref, :process, ^worker, why} -> reason(why))
    if how == :send_request, do: {why, :erpc.receive_response(id)}, else: {why, id}
  end

  # ---- what a multi call leaves in the mailbox

  defp stray do
    receive do
      {tag, ref, :process, {:worker, site}, why} when is_reference(tag) and is_reference(ref) ->
        {:tagged, site, why}

      {tag, ref, :process, pid, why}
      when is_reference(tag) and is_reference(ref) and is_pid(pid) ->
        {:tagged, node(pid), reason(why)}

      {:DOWN, _, :process, _, why} ->
        {:down, reason(why)}

      other ->
        {:other, other}
    after
      0 -> :none
    end
  end

  # The local server answers and ends; the other never answers. After the
  # timeout mc_recv_tmo takes the first reply and leaves that monitor's
  # message, which has the call's alias where 'DOWN' would be.
  def leftover(bob) do
    receive do: ({:ready, _} -> :ok)
    {:ok, _} = GenServer.start(Fix.DistributedCalls.Server, :leaving, name: :worker)
    result = GenServer.multi_call([node(), node(bob)], :worker, :part, 1000)
    {result, stray(), stray()}
  end

  # (without the timeout the reply's monitor is flushed)
  def no_leftover(_bob) do
    {:ok, _} = GenServer.start(Fix.DistributedCalls.Server, :leaving, name: :worker)
    result = GenServer.multi_call([node()], :worker, :part, 1000)
    Process.sleep(50)
    {result, stray()}
  end

  def erpc_leftover(bob) do
    me = self()

    result =
      :erpc.multicall(
        [node(bob), node(bob)],
        fn ->
          send(me, {:worker, self()})
          receive do: (:go -> :went)
        end,
        100
      )

    workers = for _ <- 1..2, do: receive(do: ({:worker, pid} -> pid))
    for pid <- workers, do: send(pid, :go)
    Process.sleep(100)
    {result, stray()}
  end

  def erpc_one_late(bob) do
    me = self()
    there = node(bob)

    result =
      :erpc.multicall(
        [node(), there],
        fn ->
          if node() == there, do: receive(do: (:go -> :went)), else: send(me, {:worker, self()})
        end,
        1000
      )

    {result, stray(), stray()}
  end

  # ---- something fails in the middle of a multi_call

  def interrupted(bob, how) do
    receive do: ({:ready, _} -> :ok)
    there = node(bob)

    helper =
      spawn(fn ->
        receive do
          {:busy, server} ->
            case how do
              :cut -> Node.disconnect(there)
              :kill -> :erlang.exit(server, :kill)
              :stop -> GlaPlus.Node.stop(there)
            end
        end
      end)

    result = GenServer.multi_call([there], :worker, {:hold, helper})
    {result, stray()}
  end

  def serve_and_park(alice) do
    {:ok, pid} = GenServer.start(Fix.DistributedCalls.Server, :ok, name: :worker)
    send(alice, {:ready, pid})
    receive do: (:never -> :ok)
  end

  # the server cuts the link itself and answers: over a new link, or lost
  def cut_by_server(bob) do
    receive do: ({:ready, _} -> :ok)
    result = GenServer.multi_call([node(bob)], :worker, :cut)
    Process.sleep(300)
    {result, stray() != :none}
  end

  def erpc_cut(bob) do
    here = node()
    :erpc.multicall([node(bob), node(bob)], fn -> Node.disconnect(here) end)
  end

  # (the program that takes every node for answering: what the check finds)
  def all_answer(bob) do
    receive do: ({:ready, _} -> :ok)
    there = node(bob)

    helper =
      spawn(fn -> receive(do: ({:busy, server} -> :erlang.exit(server, :kill))) end)

    {[{^there, answer}], []} = GenServer.multi_call([there], :worker, {:hold, helper})
    answer
  end

  def everyone_in_time(bob) do
    here = node()

    [ok: first, ok: second] =
      :erpc.multicall(
        [here, node(bob)],
        fn -> if node() == here, do: :yes, else: receive(do: (:never -> :ok)) end,
        1000
      )

    {first, second}
  end

  # ---- a reply to an alias that is closed is sent all the same

  def late_reply(alice) do
    :ok = :net_kernel.monitor_nodes(true)
    {:ok, pid} = GenServer.start(Fix.DistributedCalls.Late, alice, name: :late)
    send(alice, {:ready, pid})
    receive do: ({:nodedown, _} -> :ok)
    send(pid, :answer)
    :sys.get_state(pid)
  end

  def no_reply(alice) do
    :ok = :net_kernel.monitor_nodes(true)
    {:ok, pid} = GenServer.start(Fix.DistributedCalls.Late, alice, name: :late)
    send(alice, {:ready, pid})
    receive do: ({:nodedown, _} -> :ok)
    elem(:sys.get_state(pid), 0)
  end

  def give_up_and_cut(bob) do
    receive do: ({:ready, _} -> :ok)
    result = GenServer.multi_call([node(bob)], :late, :defer, 50)
    receive do: (:arrived -> :ok)
    true = Node.disconnect(node(bob))
    await_link()
    {result, Node.list() != [], stray()}
  end

  # (the model's nodes have these names, real nodes do not)
  defp model?, do: node() in [:left, :right]

  # For the link that a late answer makes again: 300 ms on the model's
  # clock, which are over when nothing else can happen. Real nodes are
  # looked at until it is there, for two seconds at most, and then for the
  # 300 ms: the answer makes the link and comes after it.
  defp await_link(looks \\ 200) do
    cond do
      model?() -> Process.sleep(300)
      Node.list() != [] or looks == 0 -> Process.sleep(300)
      true -> Process.sleep(10) && await_link(looks - 1)
    end
  end

  # ---- module, function and arguments of an :erpc call are the caller's

  def note(what, value) do
    Process.put(:notes, [what | Process.get(:notes, [])])
    value
  end

  def notes, do: Enum.reverse(Process.get(:notes, []))
  def here(x), do: {x, node()}
  # (the model takes a function for the target of a computed call when its
  # name is written next to its module somewhere)
  def target, do: {__MODULE__, :here, [1]}

  # (each is computed once, in the caller, in the order written)
  def computed(bob, how) do
    there = node(bob)

    result =
      case how do
        :call ->
          :erpc.call(note(:node, there), note(:module, __MODULE__), note(:function, :here), [
            note(:arg, 1)
          ])

        :multicall ->
          :erpc.multicall([there, there], note(:module, __MODULE__), note(:function, :here), [
            note(:arg, 1)
          ])

        :send_request ->
          id =
            :erpc.send_request(
              note(:node, there),
              note(:module, __MODULE__),
              note(:function, :here),
              [note(:arg, 1)]
            )

          :erpc.receive_response(id)
      end

    {result, notes(), :erpc.call(there, __MODULE__, :notes, [])}
  end

  # (a value that is no module, function or list: {erpc, badarg} in the
  # caller, before anything is sent -- for a cast too)
  def invalid(bob, op, what) do
    there = node(bob)
    me = self()
    {m, f, a} = bad(what, me)

    try do
      case op do
        :call -> :erpc.call(there, m, f, a)
        :call_timeout -> :erpc.call(there, m, f, a, 1000)
        :cast -> :erpc.cast(there, m, f, a)
        :send_request -> :erpc.send_request(there, m, f, a)
        :multicall -> :erpc.multicall([there], m, f, a)
        :multicall_timeout -> :erpc.multicall([there], m, f, a, 1000)
      end
    catch
      :error, {:erpc, :badarg} -> :badarg
    else
      _ -> :accepted
    end
  end

  defp bad(:module, me), do: {"not a module", :send, [me, :ran]}
  defp bad(:function, me), do: {:erlang, 7, [me, :ran]}
  defp bad(:args, me), do: {:erlang, :send, {me, :ran}}
end

# The real nodes run a function of one argument, the other pid.
defmodule Fix.DistributedCalls.Wrap do
  alias Fix.DistributedCalls, as: F
  def idle(pid), do: F.idle(pid)
  def serve(pid), do: F.serve(pid)
  def serve_and_park(pid), do: F.serve_and_park(pid)

  for how <- [
        :call,
        :call_timeout,
        :mfa,
        :send_request,
        :multicall,
        :local_timeout,
        :local,
        :multicall_local,
        :cast
      ] do
    def unquote(:"linked_#{how}")(pid), do: F.linked(pid, unquote(how))
  end

  for how <- [:return, :throw, :exit, :error] do
    def unquote(:"trapped_#{how}")(pid), do: F.trapped(pid, unquote(how))
  end

  for how <- [:send_request, :cast, :cast_error] do
    def unquote(:"watched_#{how}")(pid), do: F.watched(pid, unquote(how))
  end

  for how <- [:cut, :kill, :stop] do
    def unquote(:"interrupted_#{how}")(pid), do: F.interrupted(pid, unquote(how))
  end

  for how <- [:call, :multicall, :send_request] do
    def unquote(:"computed_#{how}")(pid), do: F.computed(pid, unquote(how))
  end

  for op <- [:call, :call_timeout, :cast, :send_request, :multicall, :multicall_timeout],
      what <- [:module, :function, :args] do
    def unquote(:"invalid_#{op}_#{what}")(pid), do: F.invalid(pid, unquote(op), unquote(what))
  end
end
