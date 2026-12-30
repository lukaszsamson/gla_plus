# Replies, requests, stops and names whose terms are unusual, and what they
# leave in the mailbox (step 214, test/step214_replies_test.exs). Every
# function runs on the BEAM too and gives one result there.
defmodule Fix.ServerReplies do
  defmodule Server do
    use GenServer
    def init(x), do: {:ok, x}

    # a reply that is written out, with what follows it
    def handle_call({:hand, more}, {pid, tag} = from, x) do
      send(pid, {tag, :by_hand})
      for how <- more, do: Fix.ServerReplies.answer(how, from)
      {:noreply, x}
    end

    def handle_call(:get, _from, x), do: {:reply, x, x}

    def handle_call(:twice, from, x) do
      GenServer.reply(from, :first)
      {:reply, :second, x}
    end

    def handle_call({:keep, ref}, from, x), do: {:noreply, {ref, from, x}}

    def handle_info(:answer, {_, from, _} = x),
      do:
        (
          GenServer.reply(from, :late)
          {:noreply, x}
        )

    def handle_info({:wait, me}, x) do
      send(me, :waiting)
      receive do: (:go -> {:noreply, x})
    end
  end

  defmodule Machine do
    @behaviour :gen_statem
    def callback_mode, do: :handle_event_function
    def init({state, data}), do: {:ok, state, data}

    def handle_event({:call, from}, :get, s, d),
      do: {:keep_state_and_data, {:reply, from, {s, d}}}

    def handle_event({:call, {pid, tag}}, :hand, _, _),
      do:
        (
          send(pid, {tag, :by_hand})
          :keep_state_and_data
        )

    def handle_event(:info, {:act, from}, _, _),
      do: {:keep_state_and_data, {:reply, from, :value}}
  end

  def answer(:reply, from), do: GenServer.reply(from, :again)
  def answer(:erl_reply, from), do: :gen_server.reply(from, :again)
  def answer(:plain, {pid, tag}), do: send(pid, {tag, :again})
  def answer(:alias, {_, [:alias | ref] = tag}), do: send(ref, {tag, :again})
  def answer(:alias, _), do: :no_alias

  # ---- a call that is answered by a plain send

  # the shape of the tag, and the answer to the pid or to the alias of it
  def bare_call(api, timeout, to) do
    pid =
      spawn(fn ->
        receive do
          {:"$gen_call", {from, tag}, request} ->
            to = if to == :alias and is_list(tag), do: tl(tag), else: from
            send(to, {tag, {:by_hand, request, shape(tag)}})
        end
      end)

    got = call(api, pid, :ask, timeout)
    {got, rest()}
  end

  def server_call(api, timeout, more) do
    {:ok, pid} = GenServer.start(Server, :state)
    got = call(api, pid, {:hand, more}, timeout)
    # (the server has sent the rest when it answers this)
    :state = GenServer.call(pid, :get)
    {got, rest()}
  end

  def machine_call do
    {:ok, pid} = :gen_statem.start(Machine, {:s, :d}, [])
    {:gen_statem.call(pid, :hand), rest()}
  end

  # another process answers, not the one that was called
  def third_call(timeout) do
    other = spawn(fn -> receive do: ({:for, {pid, tag}} -> send(pid, {tag, :by_other})) end)

    pid =
      spawn(fn ->
        receive do: ({:"$gen_call", from, _} -> send(other, {:for, from}))
        receive do: (:end -> :ok)
      end)

    got = GenServer.call(pid, :ask, timeout)
    send(pid, :end)
    {got, rest()}
  end

  # the answer comes after the timeout: it is a message like any other
  def late_call do
    me = self()

    pid =
      spawn(fn ->
        receive do
          {:"$gen_call", {from, tag}, _} ->
            receive do: (:go -> :ok)
            send(from, {tag, :late})
            GenServer.reply({from, tag}, :dropped)
            send(me, :sent)
        end
      end)

    got =
      try do
        GenServer.call(pid, :ask, 20)
      catch
        :exit, {reason, _} -> reason
      end

    send(pid, :go)
    receive do: (:sent -> :ok)
    {got, rest()}
  end

  defp call(:call, pid, request, timeout), do: GenServer.call(pid, request, timeout)
  defp call(:erl_call, pid, request, timeout), do: :gen_server.call(pid, request, timeout)
  defp call(:sm_call, pid, request, timeout), do: :gen_statem.call(pid, request, timeout)

  # ---- reply/2 to what is no pid

  def reply_to(api, kind) do
    Process.register(self(), :s214_me)
    ref = make_ref()
    out = out(fn -> reply(api, from(kind, ref), :value) end)
    Process.unregister(:s214_me)
    {out, rest()}
  end

  defp reply(:reply, from, v), do: GenServer.reply(from, v)
  defp reply(:erl_reply, from, v), do: :gen_server.reply(from, v)
  defp reply(:sm_reply, from, v), do: :gen_statem.reply(from, v)

  # ... in an action of a gen_statem, which ends when that fails
  def reply_action(kind) do
    {:ok, pid} = :gen_statem.start(Machine, {:s, :d}, [])
    ref = Process.monitor(pid)
    Process.register(self(), :s214_me)
    send(pid, {:act, from(kind, make_ref())})

    out =
      try do
        :gen_statem.call(pid, :get)
      catch
        _, _ ->
          receive do: ({:DOWN, ^ref, _, _, {reason, _stack}} -> {:down, tidy(reason)})
      end

    Process.unregister(:s214_me)
    {out, rest()}
  end

  # ... and a request that somebody wrote out, with that for its caller
  def odd_call(kind) do
    {:ok, pid} = GenServer.start(Server, :state)
    Process.register(self(), :s214_me)
    send(pid, {:"$gen_call", from(kind, make_ref()), :get})
    out = out(fn -> GenServer.call(pid, :get) end)
    Process.unregister(:s214_me)
    {out, rest()}
  end

  def froms do
    [
      :nobody,
      nil,
      :string,
      :integer,
      :ref,
      :me,
      :me_here,
      :nobody_here,
      :nowhere,
      :alias,
      :alias_pid
    ] ++
      [:tag_alias, :tag_alias_name, :tag_alias_other, :tag_alias_nested, :tag_gone, :pid] ++
      [:atom, :triple, :one, :list]
  end

  defp from(:nobody, _), do: {:s214_nobody, :tag}
  defp from(nil, _), do: {nil, :tag}
  defp from(:string, _), do: {"x", :tag}
  defp from(:integer, _), do: {1, :tag}
  defp from(:ref, ref), do: {ref, :tag}
  defp from(:me, _), do: {:s214_me, :tag}
  defp from(:me_here, _), do: {{:s214_me, node()}, :tag}
  defp from(:nobody_here, _), do: {{:s214_nobody, node()}, :tag}
  defp from(:nowhere, _), do: {{:s214_me, :"nowhere@127.0.0.1"}, :tag}
  defp from(:alias, _), do: {:erlang.alias(), :tag}
  defp from(:alias_pid, _), do: {self(), [:alias | :erlang.alias()]}
  defp from(:tag_alias, _), do: {:s214_nobody, [:alias | :erlang.alias()]}
  defp from(:tag_alias_name, _), do: {:s214_me, [:alias | :erlang.alias()]}
  defp from(:tag_alias_other, _), do: {"x", [:alias | :erlang.alias()]}
  defp from(:tag_alias_nested, _), do: {"x", [[:alias | :erlang.alias()] | :more]}
  defp from(:tag_gone, ref), do: {self(), [:alias | ref]}
  defp from(:pid, _), do: {self(), :tag}
  defp from(:atom, _), do: :tag
  defp from(:triple, _), do: {self(), :tag, 1}
  defp from(:one, _), do: {self()}
  defp from(:list, _), do: [self(), :tag]

  # ---- requests

  # the server answers twice; how the first answer is taken
  def request_twice(how) do
    {:ok, pid} = GenServer.start(Server, :state)
    req = :gen_server.send_request(pid, :twice)
    # (the second is not taken before the first has been, or the alias would
    # not have ended: it is taken from the mailbox then, on the BEAM too)
    got = response(how, req)
    :state = GenServer.call(pid, :get)
    {got, length(rest()) <= 1}
  end

  # an answer that is sent when the request is over
  def request_late(how) do
    {:ok, pid} = GenServer.start(Server, :state)
    req = :gen_server.send_request(pid, {:keep, make_ref()})
    got = over(how, req, pid)
    send(pid, :answer)
    _ = :sys.get_state(pid)
    {got, rest()}
  end

  defp over(:receive_timeout, req, _), do: :gen_server.receive_response(req, 0)
  defp over(:wait_timeout, req, _), do: :gen_server.wait_response(req, 0)
  defp over(:check, req, _), do: :gen_server.check_response(:other, req)
  defp over(:demonitor, req, _), do: Process.demonitor(req)
  defp over(:unalias, req, _), do: :erlang.unalias(req)

  defp over(:answered, req, pid) do
    send(pid, :answer)
    :gen_server.wait_response(req, :infinity)
  end

  # another process answers when the server is gone
  def request_dead do
    me = self()
    pid = spawn(fn -> receive do: ({:"$gen_call", from, _} -> send(me, {:from, from})) end)
    req = :gen_server.send_request(pid, :ask)
    from = receive do: ({:from, from} -> from)
    {:error, {:normal, ^pid}} = :gen_server.wait_response(req, :infinity)
    :ok = GenServer.reply(from, :late)
    rest()
  end

  # the program's own messages {ref, :ok} and the like stay
  def request_messages(how) do
    {:ok, pid} = GenServer.start(Server, :state)
    req = :gen_server.send_request(pid, {:keep, make_ref()})
    send(self(), {req, :ok})
    send(self(), {req, :state})
    got = over(how, req, pid)
    {got, rest()}
  end

  def request_hand do
    pid =
      spawn(fn -> receive do: ({:"$gen_call", {from, tag}, _} -> send(from, {tag, :by_hand})) end)

    :gen_server.receive_response(:gen_server.send_request(pid, :ask), :infinity)
  end

  defp response(:wait, req), do: :gen_server.wait_response(req, :infinity)
  defp response(:receive, req), do: :gen_server.receive_response(req, :infinity)

  # ---- stops with a timeout, and of the caller itself

  # the server is busy and answers nothing in time
  def stop_busy(how) do
    {:ok, pid} = GenServer.start(Server, :state)
    ref = Process.monitor(pid)
    send(pid, {:wait, self()})
    receive do: (:waiting -> :ok)
    got = out(fn -> stop(how, pid) end)
    alive = Process.alive?(pid)
    send(pid, :go)
    # (the request is still there)
    receive do: ({:DOWN, ^ref, _, _, reason} -> {got, alive, reason, rest()})
  end

  defp stop(:terminate, pid), do: :sys.terminate(pid, :bye, 20)
  defp stop(:terminate_now, pid), do: :sys.terminate(pid, :bye, 0)
  defp stop(:stop, pid), do: GenServer.stop(pid, :bye, 20)
  defp stop(:erl_stop, pid), do: :gen_server.stop(pid, :bye, 20)

  def terminate_timeouts do
    {:ok, pid} = GenServer.start(Server, :state)

    got =
      for t <- [-1, :never, nil] do
        {_, reason} = out(fn -> :sys.terminate(pid, :normal, t) end)
        # (receive ... after: timeout_value, inside a call or not)
        if is_tuple(reason), do: elem(reason, 0), else: reason
      end

    {got, Process.alive?(pid)}
  end

  def self_stop(how) do
    out(fn ->
      case how do
        :terminate2 -> :sys.terminate(self(), :normal)
        :terminate3 -> :sys.terminate(self(), :normal, 20)
        :terminate_infinity -> :sys.terminate(self(), :bye, :infinity)
        :erl1 -> :gen_server.stop(self())
        :erl3 -> :gen_server.stop(self(), :bye, 20)
        :sm1 -> :gen_statem.stop(self())
        :sm3 -> :gen_statem.stop({self(), node()}, :bye, 20)
        :stop1 -> GenServer.stop(self())
        :stop3 -> GenServer.stop(self(), :bye, 20)
        :agent -> Agent.stop(self())
        :supervisor -> Supervisor.stop(self())
        # (OTP 28 and 29: gen:stop takes this for the exit of the server)
        :erl_calling_self -> :gen_server.stop(self(), :calling_self, 20)
        :calling_self -> GenServer.stop(self(), :calling_self, 20)
      end
    end)
  end

  def self_stops do
    [:terminate2, :terminate3, :terminate_infinity, :erl1, :erl3, :sm1, :sm3, :stop1, :stop3] ++
      [:agent, :supervisor, :erl_calling_self, :calling_self]
  end

  # ---- atoms that the model once had a use for

  @atoms [
    :"$none",
    :"$unborn",
    :"$keep",
    :"$timeout",
    :"$fun",
    :"$nodedown",
    :"$gla_via",
    :"$undefined"
  ]

  def atom_names do
    for name <- @atoms do
      {:ok, pid} = GenServer.start(Server, name, name: name)
      again = GenServer.start(Server, name, name: name)

      found =
        {GenServer.whereis(name) == pid, Process.whereis(name) == pid,
         again == {:error, {:already_started, pid}}}

      info = Process.info(pid, :registered_name)
      got = {name, found, info, GenServer.call(name, :get), :sys.get_state(name)}
      :ok = GenServer.stop(name)
      {got, GenServer.whereis(name)}
    end
  end

  def atom_values do
    for x <- @atoms do
      {:ok, a} = Agent.start(fn -> x end)
      {:ok, m} = :gen_statem.start(Machine, {x, x}, [])
      Process.put(:x, x)
      Process.register(self(), x)
      send(x, x)
      got = receive do: (y -> y)
      Process.unregister(x)
      ref = Process.monitor(a)

      out =
        {Agent.get(a, & &1), Agent.get_and_update(a, &{&1, &1}), :gen_statem.call(m, :get),
         Process.get(:x), got}

      :ok = Agent.stop(a, {:shutdown, x})
      :ok = :gen_statem.stop(m)
      receive do: ({:DOWN, ^ref, _, _, reason} -> {out, reason})
    end
  end

  # (laws: the state of a server at the end)
  def get(srv), do: GenServer.call(srv, :get)
  def none_state?(view), do: view.state.srv == :"$none"
  def nil_state?(view), do: view.state.srv == nil

  def atom_result(x), do: x

  # ---- helpers

  def shape([:alias | ref]) when is_reference(ref), do: :alias
  def shape(ref) when is_reference(ref), do: :ref

  def rest do
    receive do
      m -> [tidy(m) | rest()]
    after
      0 -> []
    end
  end

  def out(fun) do
    tidy(fun.())
  catch
    kind, reason -> {kind, tidy(reason)}
  end

  defp tidy(me) when me == self(), do: :me
  defp tidy(pid) when is_pid(pid), do: :pid
  defp tidy(ref) when is_reference(ref), do: :ref
  defp tidy(t) when is_tuple(t), do: List.to_tuple(tidy(Tuple.to_list(t)))
  defp tidy([h | t]), do: [tidy(h) | tidy(t)]
  defp tidy(other), do: other
end
