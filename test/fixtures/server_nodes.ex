# Monitors, timers, aliases and sends between two nodes, and to nodes that are
# not there (step 214, test/step214_nodes_test.exs). Each function runs on
# real nodes too.
defmodule Fix.ServerNodes do
  @nowhere :"nowhere@127.0.0.1"

  # {module, function, arguments, the function of the other node}: each is
  # given the other's process too. What it gives is one result.
  def rows do
    [{__MODULE__, :sends, [], :idle}] ++
      for(op <- Fix.ServerRefs.ops() -- [:request], do: {Fix.ServerRefs, :far, [op], :idle}) ++
      for(
        op <- Fix.ServerRefs.ops() -- [:request],
        do: {Fix.ServerRefs, :far_unnamed, [op], :idle}
      ) ++
      for(
        f <- [:demonitor_name, :demonitor_pid, :demonitor_connected],
        o <- options(),
        do: {__MODULE__, f, [o], :named}
      ) ++
      for(o <- options(), do: {__MODULE__, :demonitor_nowhere, [o], :idle}) ++
      [
        {__MODULE__, :hand_call, [:infinity, :pid], :hand},
        {__MODULE__, :hand_call, [5000, :pid], :hand},
        {__MODULE__, :hand_call, [5000, :alias], :hand},
        {__MODULE__, :hand_reply, [:gone], :hand},
        {__MODULE__, :hand_reply, [:alias], :hand},
        {__MODULE__, :request_twice, [], :hand},
        {__MODULE__, :request_over, [], :hand},
        {__MODULE__, :timers, [], :timer_owner},
        {__MODULE__, :far_ref, [], :ref_owner},
        {__MODULE__, :monitors, [], :idle}
      ]
  end

  defp options, do: [[], [:flush], [:info], [:info, :flush]]

  # all of them on one pair of real nodes
  def every(other) do
    got =
      for {mod, fun, args, partner} = row <- rows() do
        send(other, {:run, mod, partner})
        {row, apply(mod, fun, args ++ [other])}
      end

    send(other, :stop)
    got
  end

  def partner(other) do
    receive do
      {:run, mod, fun} ->
        apply(mod, fun, [other])
        partner(other)

      :stop ->
        :ok
    end
  end

  # ---- requests to a process that answers with a send, or with reply/2

  def hand_call(time, to, other),
    do: over({GenServer.call(other, {:send, to}, time), rest()}, other)

  # (an alias of this process behind something that is no pid)
  def hand_reply(kind, other) do
    ref = if kind == :alias, do: :erlang.alias(), else: make_ref()
    over({GenServer.call(other, {:reply, {:s214_nobody, [:alias | ref]}}), rest()}, other)
  end

  # the second answer comes when the first has been taken
  def request_twice(other) do
    req = :gen_server.send_request(other, {:send, :pid})
    {:reply, got} = :gen_server.wait_response(req, :infinity)
    over({got, GenServer.call(other, {:reply, {self(), [:alias | req]}}), rest()}, other)
  end

  def request_over(other) do
    req = :gen_server.send_request(other, :never)
    send(self(), {req, :ok})
    got = :gen_server.receive_response(req, 0)
    over({got, GenServer.call(other, {:reply, {self(), [:alias | req]}}), rest()}, other)
  end

  defp over(got, other) do
    send(other, :end)
    got
  end

  def hand(other) do
    receive do
      {:"$gen_call", {from, tag}, {:send, to}} ->
        to = if to == :alias, do: tl(tag), else: from
        send(to, {tag, :by_hand})
        hand(other)

      {:"$gen_call", _, :never} ->
        hand(other)

      {:"$gen_call", from, {:reply, odd}} ->
        :ok = GenServer.reply(odd, :odd)
        GenServer.reply(from, :replied)
        hand(other)

      :end ->
        :ok
    end
  end

  defp rest do
    receive do
      {[:alias | ref], x} when is_reference(ref) -> [{:alias, x} | rest()]
      {ref, x} when is_reference(ref) -> [{:ref, x} | rest()]
    after
      0 -> []
    end
  end

  # ---- a timer of another node

  def timers(other) do
    ref = receive do: ({:timer, ref} -> ref)

    got = [
      out(fn -> Process.read_timer(ref) end),
      out(fn -> Process.cancel_timer(ref) end),
      out(fn -> :erlang.cancel_timer(ref, info: false) end),
      out(fn -> :erlang.cancel_timer(ref, async: true) end),
      rest(ref)
    ]

    send(other, :look)
    {got, receive(do: ({:still, x} -> x))}
  end

  def timer_owner(other) do
    ref = Process.send_after(self(), :never, 60_000)
    send(other, {:timer, ref})
    receive do: (:look -> :ok)
    send(other, {:still, is_integer(Process.cancel_timer(ref))})
    :ok
  end

  # ---- demonitor/2 with :info

  # of a name on a node that is not connected (yet)
  def demonitor_name(opts, other), do: demonitor({:s214_nobody, node(other)}, other, opts)
  # (a pid of it: true)
  def demonitor_pid(opts, other), do: demonitor(other, other, opts)

  defp demonitor(who, other, opts) do
    receive do: (:ready -> :ok)
    Node.disconnect(node(other))
    ref = Process.monitor(who)
    got = Process.demonitor(ref, opts)
    down = receive do: ({:DOWN, ^ref, _, _, _} -> :down), after: (200 -> :none)
    send(other, :end)
    {got, down}
  end

  # ... that is connected
  def demonitor_connected(opts, other) do
    receive do: (:ready -> :ok)
    ref = Process.monitor({:s214_other, node(other)})
    got = Process.demonitor(ref, opts)
    send(other, :end)
    got
  end

  def demonitor_nowhere(opts, other) do
    ref = Process.monitor({:s214_nobody, @nowhere})
    got = Process.demonitor(ref, opts)
    send(other, :end)
    {got, receive(do: ({:DOWN, ^ref, _, _, _} -> :down), after: (0 -> :none))}
  end

  def named(other) do
    Process.register(self(), :s214_other)
    send(other, :ready)
    receive do: (:end -> :ok)
    Process.unregister(:s214_other)
    :ok
  end

  # a reference of another node, which monitors nothing here
  def far_ref(other) do
    ref = receive do: ({:ref, ref} -> ref)

    got = [
      out(fn -> Process.demonitor(ref) end),
      out(fn -> Process.demonitor(ref, [:flush]) end),
      out(fn -> Process.demonitor(ref, [:info]) end),
      out(fn -> Process.demonitor(ref, [:flush, :info]) end),
      out(fn -> :erlang.unalias(ref) end)
    ]

    send(other, :end)
    got
  end

  def ref_owner(other) do
    send(other, {:ref, make_ref()})
    receive do: (:end -> :ok)
  end

  # ---- sends to a node that is not there

  # (first those that do not connect: while an attempt goes on, noconnect is
  # :ok too)
  def sends(other) do
    for site <- [@nowhere, :nonode@nohost],
        opts <- [[:noconnect], [:noconnect, :nosuspend], [], [:nosuspend]] do
      {opts, out(fn -> Process.send({:s214_nobody, site}, :hi, opts) end)}
    end
    |> tap(fn _ -> if other, do: send(other, :end) end)
  end

  def monitors(other) do
    for site <- [@nowhere, :nonode@nohost] do
      ref = Process.monitor({:s214_nobody, site})
      receive do: ({:DOWN, ^ref, :process, who, reason} -> {who, reason})
    end
    |> tap(fn _ -> send(other, :end) end)
  end

  def idle(_other), do: receive(do: (:end -> :ok))

  defp out(fun) do
    fun.()
  catch
    kind, reason -> {kind, reason}
  end

  defp rest(ref) do
    receive do
      {what, ^ref, x} -> [{what, x} | rest(ref)]
    after
      0 -> []
    end
  end
end

# For the model only. The partner is identical across a function's rows.
# Choose one row before the first operation, then tag its result so
# that even two equal answers have to be reached independently.
defmodule Fix.ServerNodes.Batch do
  for {mod, funs} <- [
        {Fix.ServerRefs, [:far, :far_unnamed]},
        {Fix.ServerNodes,
         [:demonitor_name, :demonitor_pid, :demonitor_connected, :demonitor_nowhere, :hand_reply]}
      ],
      fun <- funs do
    def unquote(fun)(args, peer) do
      [arg] = row = GlaPlus.Model.choose(args)
      {row, unquote(mod).unquote(fun)(arg, peer)}
    end
  end

  def hand_call(args, peer) do
    [time, to] = row = GlaPlus.Model.choose(args)
    {row, Fix.ServerNodes.hand_call(time, to, peer)}
  end
end
