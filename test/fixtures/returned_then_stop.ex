# What ran on a node and had ended before the node stopped, and what had not
# (step 209). Each function runs on :left, with bob on :right, which it stops.
defmodule Fix.ReturnedThenStop do
  alias Fix.ReturnedThenStop, as: Me

  def yes, do: :yes
  def raises, do: raise(ArgumentError)
  def throws, do: throw(:ball)
  def exits, do: exit(:gone)
  def park(_), do: receive(do: (:never -> :ok))
  def idle(_), do: :ok
  def tell(who, what), do: send(who, what)

  def hold(who) do
    send(who, {:worker, self()})
    receive do: (:go -> :yes)
  end

  defp stop(bob, value) do
    :ok = GlaPlus.Node.stop(node(bob))
    value
  end

  defp caught(fun) do
    fun.()
  catch
    kind, {:exception, %{__struct__: s}, _stack} -> {kind, s}
    kind, reason -> {kind, reason}
  end

  # ---- workers that have returned
  def erpc_call(bob), do: stop(bob, :erpc.call(node(bob), Me, :yes, []))

  def erpc_raises(bob),
    do: stop(bob, caught(fn -> :erpc.call(node(bob), Me, :raises, []) end))

  def erpc_throws(bob),
    do: stop(bob, caught(fn -> :erpc.call(node(bob), Me, :throws, []) end))

  def erpc_exits(bob),
    do: stop(bob, caught(fn -> :erpc.call(node(bob), Me, :exits, []) end))

  def erpc_multicall(bob), do: stop(bob, :erpc.multicall([node(bob)], Me, :yes, []))
  def rpc_call(bob), do: stop(bob, :rpc.call(node(bob), Me, :yes, []))
  def rpc_multicall(bob), do: stop(bob, :rpc.multicall([node(bob)], Me, :yes, []))
  def rpc_async(bob), do: stop(bob, :rpc.yield(:rpc.async_call(node(bob), Me, :yes, [])))

  def erpc_request(bob) do
    request = :erpc.send_request(node(bob), Me, :yes, [])
    stop(bob, :erpc.receive_response(request))
  end

  # the reason that the worker ends with, as a monitor has it
  def reason(bob) do
    request = :erpc.send_request(node(bob), Me, :hold, [self()])
    worker = receive do: ({:worker, pid} -> pid)
    ref = Process.monitor(worker)
    send(worker, :go)

    reason =
      receive do
        {:DOWN, ^ref, _, _, {tag, kind, value}} -> {is_reference(tag), kind, value}
      end

    stop(bob, {reason, :erpc.receive_response(request)})
  end

  # the worker of a call on the node that stops, made there
  def local_worker(bob) do
    send(bob, {:ask, self()})
    answer = receive do: ({:answer, answer} -> answer)
    stop(bob, answer)
  end

  def asks(_) do
    receive do
      {:ask, who} -> send(who, {:answer, :erpc.call(node(), Me, :yes, [], 1000)})
    end

    receive do: (:never -> :ok)
  end

  # ---- processes whose reason is no answer
  def cast(bob) do
    :ok = :erpc.cast(node(bob), Me, :tell, [self(), :done])
    receive do: (:done -> :ok)
    stop(bob, :cast)
  end

  def task(bob) do
    # (bob has started the supervisor)
    receive do: (:ready -> :ok)
    # (not linked: the end of a linked task that is still on its way when the
    # link goes is an exit with noconnection)
    task = Task.Supervisor.async_nolink({Fix.ReturnedTasks, node(bob)}, Me, :yes, [])
    stop(bob, Task.await(task, :infinity))
  end

  def supervises(alice) do
    {:ok, _} = Task.Supervisor.start_link(name: Fix.ReturnedTasks)
    send(alice, :ready)
    receive do: (:never -> :ok)
  end

  # ---- a worker that has not returned when its node stops
  def running(bob) do
    request = :erpc.send_request(node(bob), Me, :hold, [self()])
    receive do: ({:worker, _} -> :ok)
    stop(bob, :ok)
    caught(fn -> :erpc.receive_response(request) end)
  end

  # ---- one that was killed before: a crash, whatever happens to the node
  def killed(bob) do
    request = :erpc.send_request(node(bob), Me, :hold, [self()])
    worker = receive do: ({:worker, pid} -> pid)
    Process.exit(worker, :kill)
    stop(bob, caught(fn -> :erpc.receive_response(request) end))
  end

  # ---- the node starts again, and a second worker returns there
  def again(bob) do
    first = :erpc.call(node(bob), Me, :yes, [])
    :ok = GlaPlus.Node.stop(node(bob))
    :ok = GlaPlus.Node.start(node(bob))
    {first, :erpc.call(node(bob), Me, :yes, [])}
  end

  # ---- a crash of the caller: the worker is not another one
  def crashes(bob) do
    :yes = :erpc.call(node(bob), Me, :yes, [])
    stop(bob, :ok)
    exit(:boom)
  end
end
