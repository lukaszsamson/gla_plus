defmodule Campaign.Requests do
  use GenServer

  def init(_), do: {:ok, []}

  def handle_call(:hold, from, waiting), do: {:noreply, [from | waiting]}

  def handle_call(:release, _from, waiting) do
    for from <- waiting, do: GenServer.reply(from, :released)
    {:reply, :ok, []}
  end

  # The guard in gen:timeout_value/1 compares with 4294967295. Only
  # these two inputs are used. Leave all receives and cleanup to OTP.
  def timeout_value(0), do: 0
  def timeout_value(:infinity), do: :infinity

  def run(mode) do
    {:ok, server} = GenServer.start_link(__MODULE__, [])
    requests = :gen_server.send_request(server, :hold, :one, :gen_server.reqids_new())
    both = :gen_server.send_request(server, :hold, :two, requests)
    2 = :gen_server.reqids_size(both)
    exercise(mode, server, both)
  end

  defp exercise(:wait, server, both) do
    :timeout = :gen_server.wait_response(both, 0, true)
    :ok = GenServer.call(server, :release)
    {{:reply, :released}, :two, left} = :gen_server.wait_response(both, :infinity, true)
    1 = :gen_server.reqids_size(left)
    {{:reply, :released}, :one, empty} = :gen_server.receive_response(left, :infinity, true)
    :no_request = :gen_server.wait_response(empty, 0, true)
    GenServer.stop(server)
  end

  defp exercise(:abandon, server, both) do
    :timeout = :gen_server.receive_response(both, 0, true)
    :ok = GenServer.call(server, :release)
    :timeout = :gen_server.wait_response(both, 0, true)
    GenServer.stop(server)
  end

  # Incorrectly assume that waiting for zero time abandons both requests.
  defp exercise(:leak, server, both) do
    :timeout = :gen_server.wait_response(both, 0, true)
    :ok = GenServer.call(server, :release)
    GenServer.stop(server)
  end

  defp exercise(:check, server, both) do
    :no_reply = :gen_server.check_response(:unrelated, both, true)
    :ok = GenServer.call(server, :release)

    receive do
      m -> {{:reply, :released}, :two, ^both} = :gen_server.check_response(m, both, false)
    end

    receive do
      m ->
        {{:reply, :released}, :one, left} = :gen_server.check_response(m, both, true)
        1 = :gen_server.reqids_size(left)
    end

    GenServer.stop(server)
  end

  defp exercise(:down, server, both) do
    GenServer.stop(server)
    {{:error, {:normal, ^server}}, a, left} = :gen_server.wait_response(both, :infinity, true)
    {{:error, {:normal, ^server}}, b, empty} = :gen_server.wait_response(left, :infinity, true)
    true = a != b
    0 = :gen_server.reqids_size(empty)
    :ok
  end
end
