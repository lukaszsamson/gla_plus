defmodule Fix.History165 do
  # The feed is empty at the first probe. Publishing a batch brings it up.
  def serve(mode) do
    receive do
      {:probe, client} -> send(client, :down)
    end

    receive do
      {:publish, client, version, [a, b, c]} ->
        send(client, {:ack, version})

        receive do
          {:ask, ^client, 2} ->
            send(client, if(mode == :offline, do: :down, else: :up))

            batch =
              case mode do
                :extra -> [a, b, c]
                :reversed -> [b, a]
                _ -> [a, b]
              end

            if mode == :late, do: send(client, :cancelled)
            send(client, {:events, batch, if(mode == :stale, do: version - 1, else: version)})
            if mode != :late, do: send(client, :cancelled)
            if mode in [:extra, :lost], do: [], else: [c]
        end
    end
  end

  def client(server) do
    ids = [:a, :b, :c]
    send(server, {:probe, self()})
    first = receive do: (status -> status)
    send(server, {:publish, self(), 2, ids})
    ack = receive do: ({:ack, v} -> v)
    send(server, {:ask, self(), 2})
    second = receive do: (status -> status)

    {batch, version, events} =
      receive do
        {:events, ids, v} ->
          receive do
            :cancelled -> {ids, v, [{:events, :sub, ids}, {:cancel, :sub}]}
          end

        :cancelled ->
          receive do
            {:events, ids, v} -> {ids, v, [{:cancel, :sub}, {:events, :sub, ids}]}
          end
      end

    %{
      accepted: ids,
      delivered: batch,
      probes: [first, second],
      reads: [{:write, :alice, :feed, ack}, {:read, :alice, :feed, version}],
      stream: [{:ask, :sub, 2} | events]
    }
  end

  defp report(view), do: elem(view.result.alice, 1)
  def stream(view), do: report(view).stream
  def accepted(view), do: report(view).accepted
  def delivered(view), do: report(view).delivered
  def dropped(view), do: elem(view.result.bob, 1)
  def reads(view), do: report(view).reads
  def probes(view), do: report(view).probes
  def deliveries(view), do: dependencies(delivered(view))
  defp dependencies([]), do: []

  defp dependencies([id | rest]),
    do: [{:alice, id, if(id == :b, do: [:a], else: [])} | dependencies(rest)]
end
