# After a cut during an exchange of names: when are the two nodes connected
# again, and what can the node that went on do while the other one is held?
# (docs/STEP41.md, step 187)
#
# Needs OTP 27-29 and Elixir only. Three peers on 127.0.0.1, nothing in epmd;
# a random cookie for each run goes over the peers' standard input.
# Command:  elixir reconnect_held.exs [RUNS_PER_CASE]
#   (PROBE_LOGS=DIR: where the raw log goes; default: see the last line printed)
#   default RUNS: 30; about 25 min
# "held": the server waits in front of one message. OTP's code is not
# changed.
#
# Expected (seen on 27.3.4.21, 28.5.0.11 and 29.2.1, 30 runs of each case).
# The connection of a and c is cut when both servers have the other's last
# message (resolved) in front of them. b is connected to a.
#   both held, nothing else: not connected after 2 s, 30 of 30.
#   both held, then a send or Node.connect/1: connected, 30 of 30.
#   both held, then whereis_name or register_name: not connected within 1 s,
#   30 of 30 (the call waits for the held server).
#   one goes on, the other is held. It depends on whose locker had asked the
#   other node for its lock:
#     only a had: connected in every run, whichever goes on.
#       a goes on: a and b do not exchange names while c is held.
#       c goes on: it monitors the process a has a name for, which connects;
#       a and b exchange names.
#     only c had:
#       a goes on: not connected, 30 of 30; a and b exchange names.
#       c goes on: connected, 30 of 30; a cannot register, nor exchange names
#       with b, while a is held.
#     by chance both had in 21 to 26 runs of 30, only one in the others. With
#     a going on: connected in 28 of 30 on each OTP.
#   both go on, then a unregisters: :ok, and the name is gone, 30 of 30.

{:module, _, probe_epmd, _} =
  defmodule Probe.Epmd do
    # Used by the peers instead of epmd: nothing is registered outside the
    # script. The controller puts the ports in after the nodes have started.
    def start_link, do: :ignore
    def listen_port_please(_name, _host), do: {:ok, 0}

    def register_node(_name, port, _family \\ :inet) do
      :persistent_term.put(:probe_port, port)
      {:ok, 4 + :erlang.phash2(:os.perf_counter(), 1000)}
    end

    def address_please(name, _host, _family), do: {:ok, {127, 0, 0, 1}, port(name), 6}
    def port_please(name, _host, _timeout \\ :infinity), do: {:port, port(name), 6}
    def names(_host \\ nil), do: {:ok, []}
    defp port(name), do: :persistent_term.get({:probe_port_of, :erlang.list_to_atom(chars(name))})
    defp chars(n) when is_atom(n), do: :erlang.atom_to_list(n)
    defp chars(n), do: n
  end

{:module, _, probe_agent, _} =
  defmodule Probe.Agent do
    # Runs in each peer. The name server runs OTP's code. A debug function
    # of :sys, which OTP calls in the server before and after each message,
    # writes down the message and what the server has after it, and can hold
    # the server in front of a message.
    @t :probe_log

    def now, do: :os.perf_counter(:nanosecond)

    def start do
      me = self()

      pid =
        :erlang.spawn(fn ->
          :erlang.register(:probe_agent, self())
          :ets.new(@t, [:ordered_set, :public, :named_table])
          :ets.new(:probe, [:set, :public, :named_table])
          :ets.insert(:probe, {:n, 0})
          send(me, :probe_ready)
          serve()
        end)

      receive do
        :probe_ready -> :ok
      end

      tracer = :erlang.spawn(fn -> tracer(offset()) end)
      :erlang.register(:probe_tracer, tracer)
      opts = [:call, :monotonic_timestamp, {:tracer, tracer}]
      :erlang.trace(:all, true, opts)
      gns = :erlang.whereis(:global_name_server)
      :erlang.trace(gns, true, [:send, :procs, :monotonic_timestamp, {:tracer, tracer}])

      1 =
        :erlang.trace_pattern({:global, :resolve_it, 4}, [{:_, [], [{:return_trace}]}], [:local])

      1 = :erlang.trace_pattern({:net_kernel, :async_disconnect, 1}, true, [:local])
      :ok = :sys.install(:global_name_server, {:probe, &__MODULE__.hook/3, nil})
      pid
    end

    # erlang:monotonic_time -> os:perf_counter
    def offset do
      :lists.min(
        :lists.map(
          fn _ ->
            a = now()
            m = :erlang.monotonic_time(:nanosecond)
            b = now()
            {b - a, div(a + b, 2) - m}
          end,
          :lists.seq(1, 50)
        )
      )
    end

    defp tracer({_, off} = o) do
      receive do
        {:trace_ts, _pid, :send, msg, to, ts} ->
          case to(to) do
            nil -> :ok
            n -> put({ns(ts) + off, 0, 0, {:send, n, label(msg)}, nil, nil, nil, nil})
          end

          tracer(o)

        {:trace_ts, _pid, :call, {:global, :resolve_it, [_m, name, p1, p2]}, ts} ->
          put({ns(ts) + off, 0, 0, {:resolver, name, p1, p2}, nil, nil, nil, nil})
          tracer(o)

        {:trace_ts, _pid, :return_from, {:global, :resolve_it, 4}, r, ts} ->
          put({ns(ts) + off, 0, 0, {:resolver_returns, r}, nil, nil, nil, nil})
          tracer(o)

        {:trace_ts, _pid, :call, {:net_kernel, :async_disconnect, [n]}, ts} ->
          put({ns(ts) + off, 0, 0, {:async_disconnect, n}, nil, nil, nil, nil})
          tracer(o)

        # sync_other/2: a process that sends one in_sync. With `:late` set
        # it gets no time until `:resume`.
        {:trace_ts, _pid, :spawn, child, {_, _, args}, ts} ->
          if :ets.member(:probe, :late) and tells?(args) do
            try do
              :erlang.suspend_process(child)
              :ets.insert(:probe, {{:stopped, child}, now()})
              put({ns(ts) + off, 0, 0, {:in_sync_waits, child}, nil, nil, nil, nil})
            catch
              _, _ -> :ok
            end
          end

          tracer(o)

        {:resume, from} ->
          l = :ets.match(:probe, {{:stopped, :"$1"}, :_})
          :lists.foreach(fn [p] -> :erlang.resume_process(p) end, l)
          :ets.match_delete(:probe, {{:stopped, :_}, :_})
          send(from, {:resumed, :erlang.length(l)})
          tracer(o)

        {:flush, from} ->
          send(from, :flushed)
          tracer(offset())

        _ ->
          tracer(o)
      end
    end

    defp tells?([f | _]) when is_function(f) do
      {_, name} = :erlang.fun_info(f, :name)
      :lists.prefix(~c"-sync_others/1-", :erlang.atom_to_list(name))
    end

    defp tells?(_), do: false

    defp ns(ts), do: :erlang.convert_time_unit(ts, :native, :nanosecond)
    defp to({:global_name_server, n}) when n != node(), do: n
    defp to(_), do: nil

    def put(row) do
      n = :ets.update_counter(:probe, :n, 1)
      :ets.insert(@t, {{:erlang.element(1, row), n}, row})
    end

    def mark(what), do: put({now(), 0, 0, {:mark, what}, nil, nil, nil, nil})

    # ---- in the name server

    def hook(st, {:in, msg}, _), do: hook_in(st, msg)
    def hook(st, {:in, msg, _from}, _), do: hook_in(st, msg)

    def hook(st, {:noreply, s}, _) do
      after_(s, nil)
      st
    end

    def hook(st, {:out, reply, _to, s}, _) do
      after_(s, reply)
      st
    end

    def hook(st, _, _), do: st

    defp hook_in(st, msg) do
      slow()
      t = now()
      # (what it is, by what the server has when it takes it)
      l = label(msg)
      held = hold(l)
      :erlang.put(:probe_at, {t, if(held, do: now(), else: 0), l})
      st
    end

    # A slow name server: up to `ms` before each message. It changes no
    # order that is not open anyway.
    defp slow do
      case :ets.lookup(:probe, :slow) do
        [{_, ms}] when ms > 0 ->
          receive do
          after
            :rand.uniform(ms + 1) - 1 -> :ok
          end

        _ ->
          :ok
      end
    end

    defp hold(l) do
      case :ets.lookup(:probe, :hold) do
        [{_, pats}] ->
          case :lists.any(fn p -> match(p, l) end, pats) do
            true ->
              :ets.insert(:probe, {:held, l, now()})
              wait(:ets.lookup(:probe, :hold))
              :ets.delete(:probe, :held)
              true

            false ->
              false
          end

        [] ->
          false
      end
    end

    # (a `resolved` that comes before the own resolver is done is kept, and
    # is not the last message)
    defp match({:resolved, n}, {:resolved, n, {_, what, _, _}}), do: what == :apply

    defp match({k, n}, l),
      do: :erlang.element(1, l) == k and (n == :any or :erlang.element(2, l) == n)

    # (until the hold is taken away, or is another one)
    defp wait(pats) do
      receive do
      after
        1 -> :ok
      end

      if :ets.lookup(:probe, :hold) == pats, do: wait(pats)
    end

    defp after_(s, reply) do
      case :erlang.erase(:probe_at) do
        {t, h, l} ->
          r =
            case l do
              {k, _, _} when k in [:set_lock, :register, :unregister] -> reply
              _ -> nil
            end

          put({t, h, now(), l, r, known(s), lock(), names()})

        _ ->
          :ok
      end
    end

    def known(s) do
      :lists.sort(
        :lists.filtermap(
          fn
            {:connection_id, _} -> false
            k -> {true, k}
          end,
          :maps.keys(:erlang.element(3, s))
        )
      )
    end

    def lock do
      case :ets.lookup(:global_locks, :global) do
        [{_, id, refs}] -> {id(id), :lists.sort(:lists.map(fn {p, _} -> node(p) end, refs))}
        [] -> nil
      end
    end

    def names,
      do: :lists.sort(:lists.map(fn {n, p, _, _} -> {n, p} end, :ets.tab2list(:global_names)))

    defp id(l) when is_list(l), do: {:locker, :lists.sort(:lists.map(&node/1, l))}
    defp id(p) when is_pid(p), do: {:registrar, node(p)}
    defp id(o), do: {:other, o}

    # what a message is; stale: its tag is not of the session there is
    defp tag(n, t), do: if(:erlang.get({:sync_tag_my, n}) == t, do: :ok, else: :stale)

    def label(m) do
      case m do
        {:"$gen_cast", {:init_connect, _, n, _}} ->
          {:init_connect, n, nil}

        {:"$gen_cast", {:lock_is_set, n, t, _}} ->
          {:lock_is_set, n, tag(n, t)}

        {:"$gen_cast", {:exchange, n, l, _, t}} ->
          {:exchange, n, {tag(n, t), names_of(l)}}

        {:"$gen_cast", {:exchange_ops, n, t, o, r}} ->
          {:exchange_ops, n, {tag(n, t), ops(o), ops(r)}}

        {:"$gen_cast", {:resolved, n, r, k, _, _, t}} ->
          saved = :erlang.get({:save_ops, n})
          {:resolved, n, {tag(n, t), if(is_list(saved), do: :apply, else: :save), ops(r), k}}

        {:"$gen_cast", {:new_nodes, n, o, _, k, _}} ->
          {:new_nodes, n, {:ok, ops(o), k}}

        {:"$gen_cast", {:in_sync, n, _}} ->
          {:in_sync, n, nil}

        {:"$gen_cast", {:lock_set, p, b, _}} ->
          {:lock_set, node(p), {:ok, b}}

        {:"$gen_cast", {:lock_set, p, b, _, t}} ->
          {:lock_set, node(p), {tag(node(p), t), b}}

        {:"$gen_call", {p, _}, {:set_lock, {:global, i}}} ->
          {:set_lock, node(p), id(i)}

        {:"$gen_call", {p, _}, {:del_lock, {:global, i}}} ->
          {:del_lock, node(p), id(i)}

        {:"$gen_call", {p, _}, {:register, name, q, _}} ->
          {:register, node(p), {name, q}}

        {:"$gen_call", {p, _}, {:unregister, name}} ->
          {:unregister, node(p), name}

        {:"$gen_call", {p, _}, r} ->
          {:call, node(p), if(is_atom(r), do: r, else: :other)}

        {:nodeup, n, _} ->
          {:nodeup, n, nil}

        {:nodedown, n, _} ->
          {:nodedown, n, nil}

        {:extra_nodedown, n} ->
          {:extra_nodedown, n, nil}

        {:lost_connection, a, _, _, b} ->
          {:lost_connection, a, b}

        {:remove_connection, n} ->
          {:remove_connection, n, nil}

        {:cancel_connect, n, t} ->
          {:cancel_connect, n, tag(n, t)}

        {:init_connect_ack, n, t, _} ->
          {:init_connect_ack, n, tag(n, t)}

        {:DOWN, ref, :process, p, why} ->
          down(ref, p, why)

        _ ->
          {:other, nil, nil}
      end
    end

    defp down(ref, p, why) do
      n = if is_pid(p), do: node(p), else: nil

      case {:ets.lookup(:global_pid_names, ref), :ets.lookup(:global_pid_ids, ref)} do
        {[{_, name} | _], _} -> {:DOWN, n, {:name, name, why}}
        {_, [{_, res} | _]} -> {:DOWN, n, {:lock, res, why}}
        _ -> {:DOWN, n, {:unknown, why}}
      end
    end

    defp names_of(l), do: :lists.map(fn {n, p, _} -> {n, p} end, l)

    defp ops(l),
      do:
        :lists.map(
          fn
            {:insert, {n, p, _}} -> {n, p}
            {:delete, n} -> {n, :none}
          end,
          l
        )

    # ---- requests of the controller (over the standard input)

    def ask(what) do
      ref = :erlang.make_ref()
      send(:probe_agent, {:ask, self(), ref, what})

      receive do
        {^ref, r} -> r
      after
        20_000 -> {:no_answer, what}
      end
    end

    defp serve do
      receive do
        {:ask, from, ref, what} ->
          send(from, {ref, handle(what)})
          serve()
      end
    end

    defp handle({:hold, pats}), do: :ets.insert(:probe, {:hold, pats})
    defp handle({:slow, ms}), do: :ets.insert(:probe, {:slow, ms})
    defp handle(:release), do: :ets.delete(:probe, :hold)

    defp handle(:held) do
      case :ets.lookup(:probe, :held) do
        [{_, l, _}] -> l
        [] -> nil
      end
    end

    # a process that can have a name: keeps what it is sent
    defp handle(:holder) do
      p = :erlang.spawn(fn -> keep() end)

      ps =
        case :ets.lookup(:probe, :holders),
          do: (
            [{_, l}] -> l
            [] -> []
          )

      :ets.insert(:probe, {:holders, [p | ps]})
      p
    end

    # a process that has a lock on these nodes from now on
    defp handle({:locks, id, nodes}) do
      me = self()

      :erlang.spawn(fn ->
        send(me, {:locked, :global.set_lock(id, nodes, 0)})
        keep()
      end)

      receive do
        {:locked, r} -> r
      after
        3_000 -> :waits
      end
    end

    # a process that is told of the nodes that come and go
    defp handle(:watcher) do
      me = self()

      p =
        :erlang.spawn(fn ->
          :ok = :net_kernel.monitor_nodes(true)
          send(me, :watching)
          keep()
        end)

      receive do
        :watching -> :ok
      end

      :ets.insert(:probe, {:watcher, p})
      :ok
    end

    defp handle(:news) do
      [{_, p}] = :ets.lookup(:probe, :watcher)
      {_, ms} = :erlang.process_info(p, :messages)
      ms
    end

    defp handle(:late), do: :ets.insert(:probe, {:late, true})

    defp handle(:resume) do
      :ets.delete(:probe, :late)
      send(:probe_tracer, {:resume, self()})

      receive do
        {:resumed, n} -> n
      after
        5_000 -> :no_answer
      end
    end

    # The locker of the name server: found while the server is not held,
    # then stopped and let go (a process that gets no time).
    defp handle(:find_locker),
      do: :ets.insert(:probe, {:locker, :erlang.element(8, :sys.get_state(:global_name_server))})

    defp handle({:locker, what}) do
      [{_, l}] = :ets.lookup(:probe, :locker)
      if what == :stop, do: :erlang.suspend_process(l), else: :erlang.resume_process(l)
    end

    # runs f at the time t of os:perf_counter, in a process of its own
    defp handle({:at, t, id, {m, f, a}}) do
      :erlang.spawn(fn ->
        until(t)
        t0 = now()
        :ets.insert(:probe, {{:op, id}, t0, nil, :running})

        r =
          try do
            :erlang.apply(m, f, a)
          catch
            k, e -> {k, e}
          end

        :ets.insert(:probe, {{:op, id}, t0, now(), r})
        put({t0, 0, now(), {:op, id, {f, r}}, nil, nil, nil, nil})
      end)

      :ok
    end

    defp handle(:ops), do: :ets.match_object(:probe, {{:op, :_}, :_, :_, :_})

    defp handle(:view) do
      gns = :erlang.whereis(:global_name_server)
      {_, q} = :erlang.process_info(gns, :message_queue_len)

      case :ets.member(:probe, :hold) do
        true ->
          :holding

        false ->
          s = :sys.get_state(gns)
          locker = :erlang.element(8, s)
          # (a message makes the locker begin its wait anew, 200 ms and more:
          # it is asked only when no session is open)
          waiting =
            if :erlang.element(5, s) == [] and lock() == nil, do: locker(locker), else: []

          known = known(s)

          ps =
            case :ets.lookup(:probe, :holders),
              do: (
                [{_, l}] -> l
                [] -> []
              )

          %{
            known: known,
            nodes: :lists.sort(:erlang.nodes(:connected)),
            names: names(),
            lock: lock(),
            q: q,
            resolvers: :lists.map(fn r -> :erlang.element(1, r) end, :erlang.element(5, s)),
            waiting: :lists.filter(fn n -> not :lists.member(n, known) end, waiting),
            holders:
              :lists.map(
                fn p ->
                  case :erlang.process_info(p, :messages) do
                    {_, ms} -> {p, ms}
                    _ -> {p, :dead}
                  end
                end,
                ps
              )
          }
      end
    end

    defp handle(:log) do
      send(:probe_tracer, {:flush, self()})

      receive do
        :flushed -> :ok
      after
        1000 -> :ok
      end

      :lists.map(fn {_, r} -> r end, :ets.tab2list(@t))
    end

    defp locker(locker) do
      ref = :erlang.make_ref()
      send(locker, {:get_state, self(), ref})

      receive do
        {^ref, :loop_the_locker, l} -> him(l)
        {^ref, :the_locker_message, l} -> him(l)
        {^ref, where, _} -> [where]
      after
        100 -> [:busy]
      end
    end

    defp him(l) do
      :lists.map(
        fn h -> :erlang.element(2, h) end,
        :erlang.element(2, l) ++ :erlang.element(3, l)
      )
    end

    defp until(t) do
      d = t - now()

      if d > 3_000_000 do
        receive do
        after
          div(d - 2_000_000, 1_000_000) -> :ok
        end
      end

      spin(t)
    end

    defp spin(t), do: if(now() < t, do: spin(t), else: :ok)

    defp keep do
      receive do
        :never -> :ok
      end
    end
  end

defmodule Probe do
  # The controller. It is no distributed node; it talks to the peers over
  # their standard input and output.
  @sites [:a, :b, :c]

  def code(m), do: :persistent_term.get({:probe_code, m})

  def now, do: :os.perf_counter(:nanosecond)
  def otp, do: List.to_string(:erlang.system_info(:otp_release))

  # Runs f with three fresh, unconnected nodes: {result, end state, log}
  def run(opts, f) do
    id = Base.encode16(:crypto.strong_rand_bytes(5), case: :lower)
    dir = Path.join(System.tmp_dir!(), "global_probe_" <> id)
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)
    File.write!(Path.join(dir, "Elixir.Probe.Epmd.beam"), code(Probe.Epmd))
    cookie = String.to_atom(Base.encode16(:crypto.strong_rand_bytes(20)))
    pop = Keyword.get(opts, :pop, true)

    try do
      peers =
        @sites
        |> Enum.map(fn n -> Task.async(fn -> start(n, id, dir, pop) end) end)
        |> Task.await_many(60_000)
        |> Map.new()

      Process.put(:probe_peers, peers)

      for {n, p} <- peers do
        true = :peer.call(p, :erlang, :set_cookie, [cookie])
        args = inspect(:peer.call(p, :init, :get_arguments, []), limit: :infinity)
        if args =~ "cookie" or args =~ Atom.to_string(cookie), do: raise("cookie in arguments")

        {:module, _} =
          :peer.call(p, :code, :load_binary, [Probe.Agent, ~c"probe", code(Probe.Agent)])

        :peer.call(p, Probe.Agent, :start, [])
        port = :peer.call(p, :persistent_term, :get, [:probe_port])

        for {_, q} <- peers,
            do: :peer.call(q, :persistent_term, :put, [{:probe_port_of, :"#{n}-#{id}"}, port])
      end

      ctx = %{id: id, peers: peers, pop: pop}
      Process.put(:probe_gone, %{})
      Process.put(:probe_pids, %{})
      for n <- @sites, do: Process.delete({:probe_log, n})
      result = f.(ctx)
      final = settle(ctx)
      logs = for n <- @sites, into: %{}, do: {n, log(ctx, n)}
      ops = for n <- up(), {{:op, i}, t0, t1, r} <- ask(ctx, n, :ops), do: {n, i, t0, t1, r}
      tidy(ctx, %{result: result, final: final, logs: logs, ops: ops})
    after
      for {_, p} <- Process.get(:probe_peers, %{}), do: stop(p)
      Process.delete(:probe_peers)
      File.rm_rf!(dir)
    end
  end

  # (the peers of the task's process would end with it: no link)
  defp start(n, id, dir, pop) do
    {:ok, p, _} =
      :peer.start(%{
        name: ~c"#{n}-#{id}",
        host: ~c"127.0.0.1",
        longnames: true,
        connection: :standard_io,
        wait_boot: 30_000,
        args: ~w(+S 2:2 +sbwt none -kernel inet_dist_use_interface {127,0,0,1} -start_epmd false
             -epmd_module Elixir.Probe.Epmd -kernel logger_level critical
             -kernel prevent_overlapping_partitions #{pop} -kernel net_setuptime 100
             -kernel net_ticktime 3600)c ++ [~c"-pa", to_charlist(dir)]
      })

    {n, p}
  end

  defp stop(p) do
    :peer.stop(p)
  catch
    _, _ -> :ok
  end

  def up, do: @sites -- Map.keys(Process.get(:probe_gone))
  def long(ctx, n), do: :"#{n}-#{ctx.id}@127.0.0.1"
  def call(ctx, n, m, f, a, time \\ 30_000), do: :peer.call(ctx.peers[n], m, f, a, time)
  def ask(ctx, n, what), do: call(ctx, n, Probe.Agent, :ask, [what])
  # a process that can have a name: :a1 is the first of node a
  def holder(ctx, n) do
    p = ask(ctx, n, :holder)
    pids = Process.get(:probe_pids)
    k = Enum.count(pids, fn {q, _} -> node(q) == node(p) end) + 1
    Process.put(:probe_pids, Map.put(pids, p, :"#{n}#{k}"))
    p
  end

  def at(ctx, n, t, id, mfa), do: :ok = ask(ctx, n, {:at, t, id, mfa})

  def connect(ctx, n, m, t),
    do: at(ctx, n, t, {:connect, n, m}, {:net_kernel, :connect_node, [long(ctx, m)]})

  def cut(ctx, n, m, t),
    do: at(ctx, n, t, {:cut, n, m}, {:erlang, :disconnect_node, [long(ctx, m)]})

  def pat(ctx, {k, n}), do: {k, if(n == :any, do: :any, else: long(ctx, n))}
  def hold(ctx, n, pats), do: ask(ctx, n, {:hold, Enum.map(pats, &pat(ctx, &1))})
  def slow(ctx, ms), do: for(n <- up(), do: ask(ctx, n, {:slow, ms}))
  def fast(ctx), do: slow(ctx, 0)
  def ms(x), do: x * 1_000_000

  def register(ctx, n, name, p, method \\ :random_exit_name),
    do: call(ctx, n, :global, :register_name, [name, p, {:global, method}])

  def release(ctx, n), do: ask(ctx, n, :release)

  # The node ends without notice. Its log is read before.
  def halt(ctx, n) do
    Process.put({:probe_log, n}, ask(ctx, n, :log))
    Process.put(:probe_gone, Map.put(Process.get(:probe_gone), n, true))
    :peer.cast(ctx.peers[n], :erlang, :halt, [0, [flush: false]])
    now()
  end

  defp log(ctx, n), do: Process.get({:probe_log, n}) || ask(ctx, n, :log)

  def wait_held(ctx, n, ms \\ 8_000) do
    cond do
      l = ask(ctx, n, :held) -> short(ctx, l)
      ms <= 0 -> nil
      true -> Process.sleep(4) && wait_held(ctx, n, ms - 5)
    end
  end

  # Until nothing is under way for some time. A state that stays as it is
  # with something open (a session that nobody ends) is told as such.
  def settle(ctx, open_ms \\ 4_000), do: settle(ctx, nil, now(), now() + 40_000_000_000, open_ms)

  defp settle(ctx, last, since, limit, open_ms) do
    view = for n <- up(), into: %{}, do: {n, ask(ctx, n, :view)}
    same = view == last
    since = if same, do: since, else: now()
    age = div(now() - since, 1_000_000)

    quiet =
      Enum.all?(view, fn {_, v} ->
        is_map(v) and v.lock == nil and v.q == 0 and v.resolvers == [] and v.waiting == [] and
          listed(v) == v.nodes
      end)

    cond do
      quiet and age >= 200 -> Map.put(view, :settled, true)
      age >= open_ms -> Map.put(view, :settled, false)
      now() > limit -> Map.put(view, :settled, :moving)
      true -> Process.sleep(25) && settle(ctx, view, since, limit, open_ms)
    end
  end

  # ({:removing, n}: the server asked for the end of the connection to n,
  # and has not had a nodedown since)
  defp listed(v), do: Enum.reject(v.known, &match?({:removing, _}, &1))

  # Full mesh, all three in sync.
  def mesh(ctx, pairs \\ [{:a, :b}, {:b, :c}, {:a, :c}]) do
    t = now()
    for {n, m} <- pairs, do: connect(ctx, n, m, t)
    v = settle(ctx)
    true = v.settled
    v
  end

  # ---- short names: a@.. -> :a, the holder processes -> {:p, :a, 1}

  defp tidy(ctx, r) do
    log =
      for({n, l} <- r.logs, row <- l, do: {n, short(ctx, row)})
      # (when the server took it: a message that was held came earlier)
      |> Enum.sort_by(fn {_, row} -> max(elem(row, 0), elem(row, 1)) end)

    %{
      r
      | logs: log,
        final: short(ctx, r.final),
        ops: short(ctx, r.ops),
        result: short(ctx, r.result)
    }
  end

  def short(ctx, t) when is_pid(t),
    do: Process.get(:probe_pids, %{})[t] || {:pid_of, short(ctx, node(t))}

  def short(_ctx, t) when is_atom(t) do
    case Atom.to_string(t) do
      <<n::binary-1, "-", _::binary>> when n in ["a", "b", "c"] -> String.to_atom(n)
      _ -> t
    end
  end

  def short(ctx, t) when is_list(t), do: Enum.map(t, &short(ctx, &1))

  def short(ctx, t) when is_tuple(t),
    do: t |> Tuple.to_list() |> Enum.map(&short(ctx, &1)) |> List.to_tuple()

  def short(ctx, t) when is_map(t),
    do: Map.new(t, fn {k, v} -> {short(ctx, k), short(ctx, v)} end)

  def short(_ctx, t) when is_reference(t), do: :ref
  def short(_ctx, t), do: t

  # The state in the end, as one term: who is connected, what each server
  # lists, who has each name where, which processes are dead or were told.
  def ends({:ends, e}), do: e

  def ends(final) do
    sites = for {n, v} <- final, is_map(v), do: {n, v}

    {
      if(final.settled == true, do: :settled, else: {:open, final.settled}),
      # (a lock that is there when nothing moves any more)
      links: for({n, v} <- sites, m <- v.nodes, n < m or not is_map(final[m]), do: :"#{n}#{m}"),
      apart: for({n, v} <- sites, listed(v) != v.nodes, do: {n, known: v.known, nodes: v.nodes}),
      removing: for({n, v} <- sites, {:removing, m} <- v.known, do: {n, m}),
      names: for({n, v} <- sites, do: {n, v.names}),
      locked: for({n, v} <- sites, v.lock != nil, do: {n, v.lock}),
      dead: for({_, v} <- sites, {p, :dead} <- v.holders, do: p) |> Enum.sort(),
      told:
        for(
          {_, v} <- sites,
          {p, ms} when is_list(ms) and ms != [] <- v.holders,
          do: {p, Enum.map(ms, &elem(&1, 0))}
        )
    }
  end

  # ---- raw logs, one file for a script and release

  def open(name) do
    dir = System.get_env("PROBE_LOGS") || File.cwd!()
    path = Path.join(dir, "#{name}_otp#{otp()}.log")
    {:ok, io} = File.open(path, [:write, :utf8, :compressed])
    {io, path}
  end

  def write({io, _}, i, params, r) do
    IO.write(io, "RUN #{i} #{inspect(params, limit: :infinity)}\n")
    IO.write(io, "END #{inspect(ends(r.final), limit: :infinity)}\n")
    [{_, first} | _] = r.logs
    t0 = elem(first, 0)

    for {n, {t, h, d, l, reply, known, lock, names}} <- r.logs do
      us = fn x ->
        if x in [0, nil], do: "-", else: Float.to_string(Float.round((x - t0) / 1000, 1))
      end

      IO.write(
        io,
        "#{us.(t)}\t#{n}\t#{inspect(l, limit: :infinity)}\theld_until=#{us.(h)}\tdone=#{us.(d)}\t" <>
          "reply=#{inspect(reply)}\tknown=#{inspect(known)}\tlock=#{inspect(lock)}\tnames=#{inspect(names)}\n"
      )
    end
  end

  def close({io, path}) do
    File.close(io)
    path
  end

  def count(list), do: list |> Enum.frequencies() |> Enum.sort_by(fn {_, n} -> -n end)

  def args(default) do
    case System.argv() do
      [n | _] -> String.to_integer(n)
      [] -> default
    end
  end

  # The script ends in any case.
  def limit(s) do
    spawn(fn ->
      Process.sleep(s * 1000)
      IO.puts("LIMIT of #{s} s reached")
      System.halt(3)
    end)
  end
end

:persistent_term.put({:probe_code, Probe.Epmd}, probe_epmd)
:persistent_term.put({:probe_code, Probe.Agent}, probe_agent)

defmodule Probe.Analyse do
  # What a log says about the exchanges of names. The steps of the
  # exchange of the pair {x, y}, taken at a node:
  #   try    a lock request of its lockers is granted or refused
  #   locked x's locker has all its locks and says so (lock_is_set)
  #   names  the names of the other node arrive (exchange)
  #   decide the resolver of a node is done (exchange_ops)
  #   apply  an end takes names and nodes (exchange_ops or resolved, the later)
  #   told   a third node takes them (new_nodes)
  #   unlock a lock of the pair is deleted (del_lock, or DOWN)
  #   abort  an end gives the session up
  # An exchange is under way from the first `locked` until its two ends have
  # applied or given up, its third node was told, and its locks are gone.

  def steps(log) do
    {steps, _} =
      Enum.flat_map_reduce(log, %{known: %{}, lock: %{}, pend: %{}}, fn
        {_, {_, _, _, _, _, nil, _, _}}, st ->
          {[], st}

        {n, {_t, _, d, l, reply, known, lock, _}}, st ->
          had = Map.get(st.known, n, [])
          had_lock = Map.get(st.lock, n)
          gained = for m <- known -- had, is_atom(m), do: m
          lost = for {:pending, m} <- had -- known, m not in known, do: m

          freed =
            if(had_lock, do: elem(had_lock, 1), else: []) -- if(lock, do: elem(lock, 1), else: [])

          s =
            case l do
              {:set_lock, _, {:locker, p}} ->
                [{pair(p), :try, reply}]

              {:init_connect, m, _} ->
                [{pair([n, m]), :hello, nil}]

              {:cancel_connect, m, :ok} ->
                [{pair([n, m]), :cancelled, nil}]

              {:lock_is_set, m, :ok} ->
                [{pair([n, m]), :locked, nil}]

              {:lock_is_set, m, _} ->
                [{pair([n, m]), :stale, :lock_is_set}]

              {:exchange, m, {:ok, _}} ->
                [{pair([n, m]), :names, nil}]

              {:exchange, m, _} ->
                [{pair([n, m]), :stale, :exchange}]

              {:exchange_ops, m, {:ok, _, _}} ->
                [{pair([n, m]), :decide, nil}]

              {:exchange_ops, m, _} ->
                [{pair([n, m]), :stale, :exchange_ops}]

              {:resolved, m, {:stale, _, _, _}} ->
                [{pair([n, m]), :stale, :resolved}]

              {:new_nodes, m, {_, _, k}} ->
                [{told(n, m, k, had_lock), :told, from: m, locked: had_lock != nil}]

              _ ->
                []
            end

          applied =
            case l do
              {k, m, _} when k in [:exchange_ops, :resolved] ->
                if m in gained, do: [{pair([n, m]), :apply, nil}], else: []

              _ ->
                []
            end

          # (a pending entry of a node that is listed already ends nothing)
          gone = for m <- lost, m not in had, do: {pair([n, m]), :abort, elem(l, 0)}

          unlocked =
            if freed != [] and match?({:locker, _}, elem(had_lock, 0)),
              do: [
                {pair(elem(elem(had_lock, 0), 1)), :unlock,
                 {elem(l, 0), freed, held(st.lock, n, lock, elem(had_lock, 0))}}
              ],
              else: []

          s = s ++ applied ++ gone ++ unlocked
          st = %{st | known: Map.put(st.known, n, known), lock: Map.put(st.lock, n, lock)}
          {for({p, k, x} <- s, do: %{t: d, at: n, pair: p, step: k, x: x}), st}
      end)

    steps
  end

  # is this lock still there on some node
  defp held(locks, n, lock, id),
    do: Enum.any?(Map.put(locks, n, lock), fn {_, l} -> l != nil and elem(l, 0) == id end)

  defp pair(l), do: l |> Enum.uniq() |> Enum.sort() |> Enum.map_join(&to_string/1)

  # (the pair of the lock that is there; else of the sender and the new node)
  defp told(_, _, _, {{:locker, p}, _}), do: pair(p)

  defp told(n, m, k, _) do
    case for({x, _} <- k, x != n, do: x) do
      [x | _] -> pair([m, x])
      _ -> pair([m, n])
    end
  end

  # The exchanges: %{pair, from, to, ends: %{node => :apply | :abort}, told}
  def exchanges(log) do
    steps(log)
    |> Enum.reject(&(&1.step == :stale))
    |> Enum.group_by(& &1.pair)
    |> Enum.flat_map(fn {p, s} -> split(p, s, nil, []) end)
    |> Enum.sort_by(& &1.from)
  end

  defp split(_, [], nil, acc), do: acc
  defp split(_, [], x, acc), do: [x | acc]

  defp split(p, [%{step: :locked} = s | r], x, acc) do
    if x == nil or Map.has_key?(x.ends, s.at),
      do:
        split(
          p,
          r,
          %{pair: p, from: s.t, to: s.t, ends: %{}, told: [], steps: [s], closed: false},
          if(x, do: [x | acc], else: acc)
        ),
      else: split(p, r, add(x, s), acc)
  end

  defp split(p, [%{step: k} | r], x, acc) when k in [:try, :hello, :cancelled],
    do: split(p, r, x, acc)

  defp split(p, [_ | r], nil, acc), do: split(p, r, nil, acc)

  # (its ends are done and its locks are gone: what is unlocked later was
  # locked by an attempt that failed)
  defp split(p, [%{step: :unlock} | r], %{closed: true} = x, acc), do: split(p, r, x, acc)

  # (a node that is done with the exchange gives up a later session)
  defp split(p, [%{step: :abort, at: n} | r], %{ends: e} = x, acc) when is_map_key(e, n),
    do: split(p, r, x, acc)

  defp split(p, [s | r], x, acc) do
    x =
      if s.step == :unlock and map_size(x.ends) == 2 and not elem(s.x, 2),
        do: %{x | closed: true},
        else: x

    x =
      case s.step do
        k when k in [:apply, :abort] -> %{x | ends: Map.put_new(x.ends, s.at, k)}
        :told -> %{x | told: [s.at | x.told]}
        _ -> x
      end

    split(p, r, add(x, s), acc)
  end

  defp add(x, s), do: %{x | to: s.t, steps: x.steps ++ [s]}

  # Pairs of exchanges under way at once, and the steps of the later one
  # that were taken before a step of the earlier: {done first, done after}
  def overlaps(log) do
    x = exchanges(log)

    for {e, i} <- Enum.with_index(x),
        {f, j} <- Enum.with_index(x),
        i < j,
        f.from < e.to,
        e.pair != f.pair do
      %{
        first: e.pair,
        second: f.pair,
        # was a connection lost since the first one began
        lost:
          Enum.any?(log, fn {_, {t, h, _, l, _, k, _, _}} ->
            is_list(k) and elem(l, 0) in [:nodedown, :DOWN, :remove_connection, :lost_connection] and
              max(t, h) >= e.from - 2_000_000 and max(t, h) <= f.to and
              (elem(l, 0) != :DOWN or match?({_, _, {_, _, :noconnection}}, l))
          end),
        crossed:
          for(s <- f.steps, l <- e.steps, l.t > s.t, do: {{l.step, x(l)}, s.step}) |> Enum.uniq(),
        pending: for(s <- e.steps, s.t > f.from, do: {s.step, s.at, x(s)}),
        ends: {e.ends, f.ends}
      }
    end
  end

  defp x(%{step: :abort, x: x}), do: x
  defp x(%{step: :unlock, x: {k, _, _}}), do: k
  defp x(_), do: nil

  # what the sessions of other pairs do, before they have any lock, while
  # an exchange is under way
  def during(log) do
    x = exchanges(log)

    for s <- steps(log),
        s.step in [:hello, :cancelled, :abort],
        Enum.any?(x, &(&1.pair != s.pair and &1.from < s.t and &1.to > s.t)),
        uniq: true,
        do: {s.step, if(s.step == :abort, do: s.x)}
  end

  # restart_connect: a server forgets the names of a node's processes for
  # a message of a session, and lists the node all the same
  def erased(log) do
    {l, _} =
      Enum.flat_map_reduce(log, %{}, fn
        {_, {_, _, _, _, _, nil, _, _}}, had ->
          {[], had}

        {n, {_, _, _, l, _, known, _, names}}, had ->
          gone = Map.get(had, n, []) -- names

          {if(gone != [] and elem(l, 0) in [:cancel_connect, :init_connect_ack, :init_connect],
             do: [
               {elem(l, 0), at: n, from: elem(l, 1), listed: elem(l, 1) in known, erased: gone}
             ],
             else: []
           ), Map.put(had, n, names)}
      end)

    l
  end

  # lock requests of one pair while another pair has its locks
  def tries(log) do
    x = exchanges(log)

    for(
      %{step: :try} = s <- steps(log),
      Enum.any?(x, &(&1.pair != s.pair and &1.from < s.t and &1.to > s.t)),
      do: s.x
    )
    |> Enum.frequencies()
  end

  # sessions (from the nodeup) of two pairs open at once at one node
  def pending2(log) do
    Enum.any?(log, fn
      {_, {_, _, _, _, _, known, _, _}} when is_list(known) ->
        Enum.count(known, &match?({:pending, _}, &1)) > 1

      _ ->
        false
    end)
  end

  # the exchanges in the order in which they began, with how they ended
  def order(log) do
    for e <- exchanges(log) do
      ends = e.ends |> Map.values() |> Enum.uniq() |> Enum.sort()
      ends = if map_size(e.ends) < 2, do: ends ++ [:open], else: ends
      {:"#{e.pair}", ends, if(e.told == [], do: nil, else: {:told, Enum.sort(e.told)})}
    end
  end

  # the major steps, as one line
  def line(log),
    do:
      steps(log)
      |> Enum.reject(&(&1.step in [:try, :unlock]))
      |> Enum.map_join(" ", &"#{&1.pair}.#{&1.step}@#{&1.at}")

  def resolvers(log) do
    for {n, {_, _, _, {:resolver, name, p, q}, _, _, _, _}} <- log, do: {:on, n, name, p, q}
  end

  # what the name servers asked for: a request to disconnect that was
  # sent, a disconnect that was made for one
  def disconnects(log) do
    sent =
      for {n, {_, _, _, {:send, m, {:remove_connection, _, _}}, _, _, _, _}} <- log,
          do: {:asks, n, m}

    made = for {n, {_, _, _, {:async_disconnect, m}, _, _, _, _}} <- log, do: {:disconnects, n, m}
    {Enum.sort(sent), Enum.sort(made)}
  end

  def reports(log),
    do:
      Enum.count(
        log,
        &match?({_, {_, _, _, {:lost_connection, _, _}, _, k, _, _}} when is_list(k), &1)
      )

  # a message handled before it was sent, by the clock: the error of it
  def clock_error(log) do
    sent =
      for {n, {t, _, _, {:send, m, {:init_connect, _, _}}, _, _, _, _}} <- log, do: {{n, m}, t}

    got =
      for {m, {t, _, _, {:init_connect, n, _}, _, k, _, _}} when is_list(k) <- log,
          do: {{n, m}, t}

    for(
      {k, t} <- Enum.uniq_by(got, &elem(&1, 0)),
      {^k, s} <- Enum.uniq_by(sent, &elem(&1, 0)),
      t < s,
      do: s - t
    )
    |> Enum.max(fn -> 0 end)
  end

  # The tables that every probe prints for a group of runs
  def report(title, runs) do
    IO.puts("\n== #{title}: #{length(runs)} runs, OTP #{Probe.otp()}")
    table("end states", for(r <- runs, do: Probe.ends(r.final)))
    table("exchanges in order", for(r <- runs, do: order(r.logs)))
    ov = for r <- runs, do: {r, overlaps(r.logs)}
    hit = Enum.reject(ov, fn {_, o} -> o == [] end)
    IO.puts("  two exchanges under way at once: #{length(hit)} runs")

    table(
      "overlap",
      for({_, o} <- hit, x <- o, do: {{x.first, x.second}, x.ends, lost_connection: x.lost}),
      12
    )

    IO.puts(
      "  overlaps with no connection lost: #{Enum.count(hit, fn {_, o} -> Enum.any?(o, &(not &1.lost)) end)} runs"
    )

    table(
      "later step of the first after a step of the second",
      for({_, o} <- hit, x <- o, c <- x.crossed, do: c),
      60
    )

    table(
      "steps of another pair's session, without a lock, during an exchange",
      for(r <- runs, s <- during(r.logs), do: s)
    )

    IO.puts("  two sessions pending at one server: #{Enum.count(runs, &pending2(&1.logs))} runs")

    IO.puts(
      "  lock requests of another pair during an exchange: #{inspect(Enum.reduce(runs, %{}, fn r, a -> Map.merge(a, tries(r.logs), fn _, x, y -> x + y end) end))}"
    )

    table("resolver calls", for(r <- runs, do: resolvers(r.logs)))
    table("disconnects by the name servers", for(r <- runs, do: disconnects(r.logs)), 12)
    table("names erased by restart_connect", for(r <- runs, x <- erased(r.logs), do: x))
    lines = for r <- runs, do: line(r.logs)
    IO.puts("  distinct orders of the major steps: #{length(Enum.uniq(lines))}")

    IO.puts(
      "  clock error seen: #{div(Enum.max(Enum.map(runs, &clock_error(&1.logs))), 1000)} us"
    )
  end

  def table(title, list, max \\ 25) do
    c = Probe.count(list)
    IO.puts("  #{title}: #{length(c)} distinct")

    for {x, n} <- Enum.take(c, max),
        do: IO.puts("    #{n} x #{inspect(x, limit: :infinity, width: 1000)}")

    if length(c) > max, do: IO.puts("    (#{length(c) - max} more)")
  end
end

# does the name server of n have m (pending: a session with it) by now
defmodule Probe.Wait do
  def knows(ctx, n, m, k \\ 400) do
    key =
      case m do
        {:pending, m} -> {:pending, Probe.long(ctx, m)}
        m -> Probe.long(ctx, m)
      end

    s = :peer.call(ctx.peers[n], :sys, :get_state, [:global_name_server])

    cond do
      Map.has_key?(elem(s, 2), key) -> true
      k == 0 -> false
      true -> Process.sleep(5) && knows(ctx, n, m, k - 1)
    end
  end

  # the end of the session of n with m, by the message that did it
  def whereis(ctx, name),
    do:
      for(
        n <- Probe.up(),
        do: Probe.short(ctx, Probe.call(ctx, n, :global, :whereis_name, [name]))
      )
end

Probe.limit(12_000)
runs = Probe.args(30)
io = Probe.open("reconnect_held")

defmodule Case do
  import Probe

  def nodes(ctx),
    do: for(n <- [:a, :b, :c], do: {n, short(ctx, call(ctx, n, :erlang, :nodes, []))})

  def link(ctx, n, m), do: long(ctx, m) in call(ctx, n, :erlang, :nodes, [])

  def until(f, ms) do
    t0 = now()
    until(f, t0 + ms(ms), t0)
  end

  defp until(f, limit, t0) do
    cond do
      f.() -> true
      now() > limit -> false
      true -> Process.sleep(5) && until(f, limit, t0)
    end
  end

  # The program of test/fixtures/global_late.ex up to its second cut: the
  # three are connected, a leaves b, all come apart; a has the name :n and
  # connects to c. Both servers are held in front of `resolved` (the last
  # message of the exchange); a cuts. `first`: whose locker begins; the
  # other one is stopped until that one has the lock on both nodes. Else
  # both begin at about the same time, as they do by themselves.
  def cut_held(ctx, first \\ nil) do
    for n <- [:a, :c], do: ask(ctx, n, :find_locker)
    mesh(ctx)
    cut(ctx, :a, :b, now())
    apart = until(fn -> Enum.all?(nodes(ctx), &match?({_, []}, &1)) end, 5_000)
    settle(ctx)
    :yes = register(ctx, :a, :n, holder(ctx, :a))
    other = %{a: :c, c: :a}[first]
    if other, do: ask(ctx, other, {:locker, :stop})
    hold(ctx, :a, [{:exchange_ops, :c}])
    hold(ctx, :c, [{:exchange_ops, :a}])
    connect(ctx, :a, :c, now() + ms(10))

    if other do
      true = until(fn -> call(ctx, other, Probe.Agent, :lock, []) != nil end, 5_000)
      ask(ctx, other, {:locker, :go})
    end

    done = for n <- [:a, :c], do: wait_held(ctx, n, 5_000) != nil
    hold(ctx, :a, [{:resolved, :c}])
    hold(ctx, :c, [{:resolved, :a}])
    held = for n <- [:a, :c], do: until(fn -> at_last?(ctx, n) end, 5_000)
    true = call(ctx, :a, :erlang, :disconnect_node, [long(ctx, :c)])

    if apart and done ++ held == [true, true, true, true],
      do: :held,
      else: {:not_held, done, held}
  end

  defp at_last?(ctx, n), do: match?({:resolved, _, _}, ask(ctx, n, :held))

  # Whose locker had asked the other server for its lock, for the exchange
  # that was cut: from the registration to the first `resolved`.
  def asked(r) do
    r.logs
    |> Enum.sort_by(fn {_, row} -> elem(row, 0) end)
    |> Enum.drop_while(&(not match?({:a, {_, _, _, {:register, _, {:n, _}}, _, _, _, _}}, &1)))
    |> Enum.take_while(
      &(not match?({_, {_, _, _, {:resolved, _, {_, :apply, _, _}}, _, _, _, _}}, &1))
    )
    |> Enum.flat_map(fn
      {n, {_, _, _, {:set_lock, from, {:locker, [:a, :c]}}, _, _, _, _}} when n != from -> [from]
      _ -> []
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end
end

show = fn title, rs, max ->
  IO.puts("\n#### OTP #{Probe.otp()} #{title}")
  Probe.Analyse.table("result", for(r <- rs, do: r.result), max)
end

go = fn title, name, first, f ->
  rs =
    1..runs
    |> Task.async_stream(
      fn i ->
        {i, Probe.run([pop: true], fn ctx -> {Case.cut_held(ctx, first), f.(ctx)} end)}
      end,
      max_concurrency: 4,
      timeout: :infinity
    )
    |> Enum.map(fn {:ok, {i, r}} ->
      Probe.write(io, i, [case: name], r)
      r
    end)

  show.(title, rs, 25)
  rs
end

# 1. Nobody goes on (seeds 47 and 50: "the nodes reconnect" is next).
go.("both held: are a and c connected within 2 s?", :both, nil, fn ctx ->
  Case.until(fn -> Case.link(ctx, :a, :c) end, 2_000)
end)

# 2. The same, and a process does something that needs the connection.
for {name, mfa} <- [
      send: fn ctx -> {:erlang, :send, [{:nobody, Probe.long(ctx, :c)}, :hello]} end,
      connect: fn ctx -> {:net_kernel, :connect_node, [Probe.long(ctx, :c)]} end,
      whereis: fn _ -> {:global, :whereis_name, [:n]} end,
      register: fn ctx -> {:global, :register_name, [:other, Probe.holder(ctx, :a)]} end
    ] do
  go.("both held, then on a #{name}: connected within 1 s?", name, nil, fn ctx ->
    Probe.at(ctx, :a, Probe.now(), name, mfa.(ctx))
    Case.until(fn -> Case.link(ctx, :a, :c) end, 1_000)
  end)
end

# 3. One goes on: it applies the names and handles its nodedown; the other
# one stays held (seed 44 has a go on). Does a registration on the one that
# went on return? Then it connects to b, which is free: do these two
# exchange their names while the other is held?
for {x, y} <- [a: :c, c: :a], first <- [nil, :a, :c] do
  rs =
    go.(
      "#{x} goes on and #{y} is held; begun by #{first || "chance"}",
      {:one, x, first},
      first,
      fn ctx ->
        Probe.release(ctx, x)
        back = Case.until(fn -> Case.link(ctx, x, y) end, 1_500)
        holder = Probe.holder(ctx, x)
        Probe.at(ctx, x, Probe.now(), :reg, {:global, :register_name, [:other, holder]})

        yes =
          Case.until(
            fn -> Enum.any?(Probe.ask(ctx, x, :ops), &match?({{:op, :reg}, _, _, :yes}, &1)) end,
            1_000
          )

        Probe.connect(ctx, x, :b, Probe.now())
        sync = Probe.Wait.knows(ctx, x, :b, 300)
        still = Probe.ask(ctx, y, :held) != nil
        Probe.release(ctx, y)
        then = Case.until(fn -> Probe.Wait.knows(ctx, x, :b, 0) end, 5_000)
        [connected: back, registers: yes, in_sync_with_b: sync, held: still, in_sync_later: then]
      end
    )

  Probe.Analyse.table(
    "whose locker had asked the other node, and result",
    for(r <- rs, do: {Case.asked(r), elem(r.result, 1)})
  )
end

# 4. Both go on, and a gives the name up as soon as the two are connected
# again (seeds 37 and 56): it is gone on a at once, or after an exchange
# that was sooner.
go.("both go on, then a unregisters", :both_go, nil, fn ctx ->
  Probe.release(ctx, :c)
  Probe.release(ctx, :a)
  back = Case.until(fn -> Case.link(ctx, :a, :c) end, 2_000)
  ok = Probe.call(ctx, :a, :global, :unregister_name, [:n])
  gone = Probe.call(ctx, :a, :global, :whereis_name, [:n])
  [connected: back, unregister: ok, then_on_a: gone]
end)

IO.puts("raw log: " <> Probe.close(io))
