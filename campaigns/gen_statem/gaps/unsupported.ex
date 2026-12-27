# One small use each of what gen_statem can do; which of them the check takes?
defmodule GS.U.M do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(arg), do: {:ok, :a, arg}
  def handle_event({:call, from}, :get, s, _), do: {:keep_state_and_data, [{:reply, from, s}]}
  def handle_event({:call, f}, :reply_1, _, _), do: list(:gen_statem.reply([{:reply, f, :r}]))
  def handle_event({:call, f}, :reply_1_one, _, _), do: list(:gen_statem.reply({:reply, f, :r}))

  def handle_event({:call, f}, {:acts, acts}, _, _),
    do: {:keep_state_and_data, [{:reply, f, :ok} | acts]}

  def handle_event({:call, _}, :bad_from, _, _),
    do: {:keep_state_and_data, [{:reply, :nobody, 1}]}

  def handle_event(type, content, _, owner) do
    send(owner, {type, content})
    :keep_state_and_data
  end

  defp list(:ok), do: :keep_state_and_data
end

defmodule GS.U.Other do
  @behaviour :gen_statem
  def callback_mode, do: :handle_event_function
  def init(arg), do: {:ok, :a, arg}
  def handle_event({:call, from}, _, _, _), do: {:keep_state_and_data, [{:reply, from, :other}]}
end

defmodule GS.U.Loop do
  @behaviour :gen_statem
  def callback_mode, do: [:handle_event_function, :state_enter]
  def init(_), do: {:ok, :a, 0}
  def handle_event(:enter, _, _, n) when n < 2, do: {:repeat_state, n + 1}
  def handle_event(:enter, _, _, _), do: :keep_state_and_data
  def handle_event({:call, from}, _, _, n), do: {:keep_state_and_data, [{:reply, from, n}]}
end

defmodule GS.U do
  alias GS.U.M

  defp start do
    {:ok, pid} = :gen_statem.start_link(M, self(), [])
    pid
  end

  defp acts(acts) do
    pid = start()
    :ok = :gen_statem.call(pid, {:acts, acts})
    pid
  end

  defp told do
    receive do
      {type, content} -> {type, content}
    end
  end

  def reply_1, do: :gen_statem.call(start(), :reply_1)
  def reply_1_one, do: :gen_statem.call(start(), :reply_1_one)

  # ---- start options and other starts
  def name_local do
    {:ok, pid} = :gen_statem.start_link({:local, :gs_u}, M, self(), [])
    got = :gen_statem.call(:gs_u, :get)
    :gen_statem.stop(pid)
    got
  end

  def start_timeout do
    {:ok, pid} = :gen_statem.start_link(M, self(), timeout: 1000)
    :gen_statem.call(pid, :get)
  end

  def hibernate_after do
    {:ok, pid} = :gen_statem.start_link(M, self(), hibernate_after: 10)
    :gen_statem.call(pid, :get)
  end

  def spawn_opt do
    {:ok, pid} = :gen_statem.start_link(M, self(), spawn_opt: [priority: :high])
    :gen_statem.call(pid, :get)
  end

  def start_monitor do
    {:ok, {pid, _}} = :gen_statem.start_monitor(M, self(), [])
    :gen_statem.call(pid, :get)
  end

  def enter_loop do
    me = self()
    :gen_statem.call(:proc_lib.spawn(fn -> :gen_statem.enter_loop(M, [], :b, me) end), :get)
  end

  # ---- actions
  def change_module, do: :gen_statem.call(acts([{:change_callback_module, GS.U.Other}]), :x)
  def push_module, do: :gen_statem.call(acts([{:push_callback_module, GS.U.Other}]), :x)

  def options_none do
    acts([{:state_timeout, 50, :s, []}])
    told()
  end

  def options_abs do
    acts([{:state_timeout, :erlang.monotonic_time(:millisecond) + 50, :s, [abs: true]}])
    told()
  end

  def bad_from do
    Process.flag(:trap_exit, true)
    pid = start()

    try do
      :gen_statem.call(pid, :bad_from)
    catch
      :exit, _ -> :call_exits
    end
  end

  def unknown_action do
    Process.flag(:trap_exit, true)
    pid = start()

    try do
      :gen_statem.call(pid, {:acts, [:nonsense]})
    catch
      :exit, _ -> :call_exits
    end
  end

  def repeat_in_enter do
    {:ok, pid} = :gen_statem.start_link(GS.U.Loop, 0, [])
    :gen_statem.call(pid, :n)
  end

  # ---- requests without waiting
  def send_request do
    id = :gen_statem.send_request(start(), :get)
    :gen_statem.receive_response(id, 1000)
  end

  def receive_response_1,
    do: :gen_statem.receive_response(:gen_statem.send_request(start(), :get))

  def wait_response, do: :gen_statem.wait_response(:gen_statem.send_request(start(), :get), 1000)

  def check_response do
    id = :gen_statem.send_request(start(), :get)
    :gen_statem.check_response(receive(do: (m -> m)), id)
  end

  def collection do
    ids = :gen_statem.send_request(start(), :get, :label, :gen_statem.reqids_new())
    {{:reply, reply}, label, rest} = :gen_statem.receive_response(ids, 1000, true)
    {reply, label, :gen_statem.reqids_size(rest)}
  end

  def reqids_add do
    id = :gen_statem.send_request(start(), :get)
    ids = :gen_statem.reqids_add(id, :label, :gen_statem.reqids_new())
    :gen_statem.reqids_size(ids)
  end

  # ---- sys
  def replace_state do
    pid = start()
    {:c, _} = :sys.replace_state(pid, fn {_, data} -> {:c, data} end)
    :gen_statem.call(pid, :get)
  end

  def suspend do
    pid = start()
    :ok = :sys.suspend(pid)
    :gen_statem.cast(pid, :e)
    :ok = :sys.resume(pid)
    told()
  end

  def sys_terminate do
    Process.flag(:trap_exit, true)
    pid = start()
    :ok = :sys.terminate(pid, :shutdown)
    receive(do: ({:EXIT, ^pid, reason} -> reason))
  end

  # ---- calls
  def call_itself do
    :gen_statem.call(self(), :x)
  catch
    :exit, {reason, _} -> reason
  end

  def ends(view), do: view.result.c1
end
