defmodule Campaign.Overload do
  # Start in an empty window, or just after a full one expired. In both
  # cases at most one event should reach handle_load/2 in the new burst.
  def run(mode) when mode in [:fresh, :rollover] do
    now = :erlang.monotonic_time(:microsecond)
    {start, count} = if mode == :fresh, do: {now, 0}, else: {now - 500_001, 1}

    state =
      Map.merge(:logger_olp.get_default_opts(), %{
        id: :demo,
        mode: :async,
        mode_ref: {:logger_olp, :demo},
        module: __MODULE__,
        cb_state: [],
        last_load_ts: start,
        last_qlen: 0,
        burst_limit_enable: true,
        burst_limit_max_count: 1,
        burst_limit_window_time: 500,
        burst_win_ts: start,
        burst_msg_count: count
      })

    # One queue check per load and another per accepted event.
    Process.put(:qlens, [0, 0, 0, 0, 0, 0])
    {:reply, :ok, s, 100} = :logger_olp.handle_call({:"$olp_load", :a}, nil, state)
    {:reply, _, s, 100} = :logger_olp.handle_call({:"$olp_load", :b}, nil, s)
    {:reply, :dropped, s, 100} = :logger_olp.handle_call({:"$olp_load", :c}, nil, s)
    Enum.reverse(s.cb_state)
  end

  def run(mode) do
    parent = self()
    server = spawn(fn -> server(parent) end)
    request = :gen_server.send_request(server, {:"$olp_load", :request})
    :ok = :gen_server.cast(server, {:"$olp_load", :cast})
    send(server, :marker)
    if mode == :abandon, do: :timeout = :gen_server.receive_response(request, 0)
    send(server, :go)
    if mode == :live, do: {:reply, :dropped} = :gen_server.receive_response(request, :infinity)

    receive do
      :done -> :ok
    end

    receive do
      {[:alias | ^request], :dropped} -> :late_reply
    after
      0 -> :clean
    end
  end

  def observed(view), do: elem(view.result.c1, 1)

  def handle_load(event, events), do: [event | events]

  def notify(note, []), do: [note]

  defp server(parent) do
    receive do: (:go -> :ok)

    state =
      Map.merge(:logger_olp.get_default_opts(), %{
        id: :demo,
        mode: :async,
        mode_ref: {:logger_olp, :demo},
        module: __MODULE__,
        cb_state: [],
        last_load_ts: 0,
        flush_qlen: 3,
        drop_mode_qlen: 2,
        sync_mode_qlen: 1
      })

    # The request, cast and marker are queued before :go. The marker
    # is the only one of the three left when the flush has finished.
    Process.put(:qlens, [3, 1])

    {:noreply, %{mode: :async, last_qlen: 1, cb_state: [{:flushed, 2}]}, 100} =
      :logger_olp.handle_cast({:"$olp_load", :first}, state)

    receive do: (:marker -> send(parent, :done))
  end

  def info(pid, :message_queue_len) when pid == self() do
    [len | rest] = Process.get(:qlens)
    Process.put(:qlens, rest)
    {:message_queue_len, len}
  end

  def flag(:priority, :high), do: :normal
  def flag(:priority, :normal), do: :high
  def now(:microsecond), do: 0
end
