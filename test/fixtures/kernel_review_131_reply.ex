# Controls of step 131 (test/step131_kernel_review_test.exs): the reply of
# {:stop, reason, reply, state} to a caller on another node, when
# terminate/2 does not return. gen_server sends it all the same, in the
# `after` of its call of terminate, unless the process is killed there.
#
# Two nodes, left and right. alice on the left is given bob's pid, bob on
# the right alice's; bob starts the server and tells alice its pid. The
# same functions run in the model and on two real nodes.
defmodule Fix.KernelReview131.Stopper do
  use GenServer

  def init(how), do: {:ok, how}

  def handle_call(:stop, _from, how), do: {:stop, :normal, :bye, how}

  def terminate(_reason, :returns), do: :ok
  def terminate(_reason, :raises), do: raise("no")
  def terminate(_reason, :exits), do: exit(:no)
  # (a name nobody has: ArgumentError, raised by the send itself)
  def terminate(_reason, :sends), do: send(:nobody_131, :no)
  # (... and an exit, raised by the call)
  def terminate(_reason, :calls), do: GenServer.call(:nobody_131, :no)
  # A self-exit must take effect before gen_server can reply. Process.exit/2
  # can send an asynchronous exit signal on Elixir 1.21.
  def terminate(_reason, :kills), do: :erlang.exit(self(), :kill)
  # The asynchronous form (what Elixir 1.21 compiles Process.exit/2 to): the
  # call returns, and the signal is one of the process to itself.
  def terminate(_reason, :signals), do: :erlang.exit_signal(self(), :kill)

  def terminate(_reason, {:signals, n}) do
    :erlang.exit_signal(self(), :kill)
    spin(n)
  end

  defp spin(0), do: :ok
  defp spin(n), do: spin(n - 1)
end

defmodule Fix.KernelReview131.Reply do
  alias Fix.KernelReview131.Stopper

  # the caller: what the call gives
  def asks(_bob) do
    server = receive(do: ({:server, pid} -> pid))

    try do
      {:ok, GenServer.call(server, :stop, :infinity)}
    catch
      :exit, {reason, {GenServer, :call, _}} -> {:exit, reason}
    end
  end

  defp serves(alice, how) do
    {:ok, server} = GenServer.start(Stopper, how)
    send(alice, {:server, server})
    :served
  end

  def serves_returns(alice), do: serves(alice, :returns)
  def serves_raises(alice), do: serves(alice, :raises)
  def serves_exits(alice), do: serves(alice, :exits)
  def serves_sends(alice), do: serves(alice, :sends)
  def serves_calls(alice), do: serves(alice, :calls)
  def serves_kills(alice), do: serves(alice, :kills)
  def serves_signals(alice), do: serves(alice, :signals)

  # A process that is no GenServer sends itself the signal and goes on:
  # how far it gets is what its monitor can tell.
  def signals_itself(_bob) do
    me = self()

    {pid, ref} =
      spawn_monitor(fn ->
        :erlang.exit_signal(self(), :kill)
        send(me, :first)
        send(me, :second)
      end)

    reason = receive(do: ({:DOWN, ^ref, _, ^pid, reason} -> reason))
    {reason, taken(:first), taken(:second)}
  end

  defp taken(what) do
    receive do
      ^what -> true
    after
      0 -> false
    end
  end

  def idle(_alice), do: :ok

  # ... and what a monitor of the server reads at the end
  def watches_signals(alice) do
    {:ok, server} = GenServer.start(Stopper, :signals)
    ref = Process.monitor(server)
    send(alice, {:server, server})
    receive do: ({:DOWN, ^ref, _, _, reason} -> reason)
  end
end
