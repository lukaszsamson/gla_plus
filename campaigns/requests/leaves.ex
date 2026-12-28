defmodule Campaign.RequestLeaves do
  # One operation: ask a server that holds the request back, and stop waiting.
  # Another process has the server answer at any moment.
  alias Campaign.Requests
  alias GlaPlus.Operation

  def run(mode) do
    {:ok, server} = GenServer.start_link(Requests, [])
    result = Operation.run(:ask, fn -> ask(mode, server) end)
    # Whatever the server still held is answered now.
    :ok = GenServer.call(server, :release, :infinity)
    :ok = GenServer.stop(server)
    result
  end

  # The caller is told that the time is up; the request stays with the server.
  defp ask(:call, server) do
    release(server)

    try do
      GenServer.call(server, :hold, 0)
    catch
      :exit, {:timeout, _} -> :gave_up
    end
  end

  # The message of a call without its alias, as before OTP 24.
  defp ask(:by_hand, server) do
    release(server)
    ref = make_ref()
    send(server, {:"$gen_call", {self(), ref}, :hold})

    receive do
      {^ref, reply} -> reply
    after
      0 -> :gave_up
    end
  end

  # receive_response/3 gives the requests up when the time is up,
  # wait_response/3 does not.
  defp ask(mode, server) when mode in [:abandon, :wait] do
    one = :gen_server.send_request(server, :hold, :one, :gen_server.reqids_new())
    both = :gen_server.send_request(server, :hold, :two, one)
    :ok = GenServer.cast(server, :release)

    response =
      case mode do
        :abandon -> :gen_server.receive_response(both, 0, true)
        :wait -> :gen_server.wait_response(both, 0, true)
      end

    case response do
      :timeout -> :gave_up
      {{:reply, :released}, _, left} -> rest(mode, left)
    end
  end

  # One reply has come: the other request is given up with the collection.
  defp rest(:abandon, left) do
    case :gen_server.receive_response(left, 0, true) do
      :timeout -> :gave_up
      {{:reply, :released}, _, _} -> :released
    end
  end

  defp rest(:wait, _left), do: :gave_up

  defp release(server), do: spawn(fn -> GenServer.cast(server, :release) end)
end
