# After a cut during an exchange of names of :global: do the two nodes
# connect again before a name server has handled its messages of it?
# (docs/STEP41.md, step 188; the case with both last messages on their way is
# in reconnect_held.exs)
#
# Needs OTP 27-29 and Elixir only. Three peers on 127.0.0.1, nothing in epmd;
# a random cookie for each run goes over the peers' standard input.
# Command:  elixir early_connection.exs [RUNS_PER_CASE]
#   (PROBE_LOGS=DIR: where the raw log goes; default: the current directory)
#   default RUNS: 30
# "held": the server waits in front of one message. OTP's code is not
# changed. "not connected": within 2 s.
#
# Expected (seen on 27.3.4.21, 28.5.0.11 and 29.2.1, 30 of 30 runs of each
# case on each):
#   1. no last message. Both servers held in front of lock_is_set, or of
#      exchange_ops with one or two names: not connected; a goes on:
#      connected. a's locker still asks c for its lock: connected at once.
#   2. the connection to a third node. The end and its partner held in front
#      of exchange_ops: not connected, nor when the partner goes on;
#      connected when both have. The partner has applied and the end is held:
#      not connected, connected when it goes on. The locker still asks the
#      partner, and would ask the third node next: connected as soon as the
#      partner has answered, with the server held.
#   3. cut again while a last message is kept. Both held, connected by a
#      program, cut: not connected. a has gone on, c is held, connected, cut:
#      not connected; c goes on: connected.
#      In these last cases the two servers then begin their session anew for
#      each other's messages without an end. With nothing of this script in
#      them, both were busy at each look three and four seconds later
#      (servers_never_done: [true]) in 116, 115 and 119 of 120 runs, and
#      [true, false] in the others. The script ends that with a cut.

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

:persistent_term.put({:probe_code, Probe.Epmd}, probe_epmd)
:persistent_term.put({:probe_code, Probe.Agent}, probe_agent)

defmodule Case do
  import Probe

  def link(ctx, n, m), do: long(ctx, m) in call(ctx, n, :erlang, :nodes, [])
  def alive(p, ctx, n), do: call(ctx, n, :erlang, :is_process_alive, [p])

  def until(f, ms), do: until(f, now() + ms(ms), nil)

  defp until(f, limit, _) do
    cond do
      f.() -> true
      now() > limit -> false
      true -> Process.sleep(4) && until(f, limit, nil)
    end
  end

  def disconnect(ctx, n, m), do: call(ctx, n, :erlang, :disconnect_node, [long(ctx, m)])
  def link_now(ctx, n, m), do: call(ctx, n, :net_kernel, :connect_node, [long(ctx, m)])

  # all connections of these nodes end, and nothing is under way
  def apart(ctx) do
    for n <- [:a, :b, :c], m <- [:a, :b, :c], n != m, do: disconnect(ctx, n, m)

    true =
      until(fn -> Enum.all?([:a, :b, :c], &(call(ctx, &1, :erlang, :nodes, []) == [])) end, 5_000)

    settle(ctx)
  end

  # Is this in the mailbox of n's name server?
  def waiting?(ctx, n, kind, from) do
    gns = call(ctx, n, :erlang, :whereis, [:global_name_server])
    {_, ms} = call(ctx, n, :erlang, :process_info, [gns, :messages])

    Enum.any?(ms, fn
      {:"$gen_cast", m} -> elem(m, 0) == kind and elem(m, 1) == long(ctx, from)
      m when is_tuple(m) -> elem(m, 0) == kind and elem(m, 1) == long(ctx, from)
      _ -> false
    end)
  end

  def held?(ctx, n, kind, from) do
    case ask(ctx, n, :held) do
      nil -> false
      l -> elem(l, 0) == kind and elem(l, 1) == long(ctx, from)
    end
  end

  # on which node a resolver ran, for which processes, in this order
  def resolvers(r),
    do: for({n, {_, _, _, {:resolver, _, p, q}, _, _, _, _}} <- r.logs, do: {:"on_#{n}", p, q})

  def table(title, list) do
    c = Probe.count(list)
    IO.puts("  #{title}: #{length(c)} distinct")
    for {x, n} <- c, do: IO.puts("    #{n} x #{inspect(x, limit: :infinity, width: 1000)}")
  end
end

Probe.limit(3_000)
runs = Probe.args(30)
io = Probe.open("early_connection")

defmodule Early do
  import Probe
  import Case

  # Three nodes that are apart. The lockers can be stopped from now on.
  def ready(ctx) do
    for n <- [:a, :b, :c], do: ask(ctx, n, :find_locker)
    mesh(ctx)
    apart(ctx)
  end

  # x and y connect. The locker of x asks y for its lock; that of y gets no
  # time until x's has the locks (y's server has it, or `asked`: is held in
  # front of the request).
  def begin(ctx, x, y, asked \\ nil) do
    ask(ctx, y, {:locker, :stop})
    link_now(ctx, x, y)

    if asked,
      do: true = until(fn -> held?(ctx, asked, :set_lock, x) end, 8_000),
      else: true = until(fn -> locked_by(ctx, y) == x end, 8_000)

    ask(ctx, y, {:locker, :go})
  end

  defp locked_by(ctx, n) do
    case call(ctx, n, Probe.Agent, :lock, []) do
      {{:locker, _}, [by]} -> short(ctx, by)
      _ -> nil
    end
  end

  # both servers wait in front of this message of the other
  def both(ctx, {x, y}, kind) do
    true = until(fn -> held?(ctx, x, kind, y) end, 8_000)
    true = until(fn -> held?(ctx, y, kind, x) end, 8_000)
  end

  def linked(ctx, x, y, ms \\ 2_000), do: until(fn -> link(ctx, x, y) end, ms)

  # The logs end here.
  def quiet(ctx) do
    for n <- [:a, :c] do
      Process.put({:probe_log, n}, ask(ctx, n, :log))
      call(ctx, n, :erlang, :trace, [:all, false, [:all]])
    end
  end

  # Two servers that begin their session anew for each other's messages,
  # without an end: what they do in 100 ms, three and four seconds later,
  # when nothing of this script is in them any more. Then it is stopped
  # (the logs would be too long).
  def endless(ctx) do
    for n <- [:a, :c], do: call(ctx, n, :sys, :no_debug, [:global_name_server])
    Process.sleep(3_000)
    first = for n <- [:a, :c], do: busy?(ctx, n)
    Process.sleep(1_000)
    r = first ++ for(n <- [:a, :c], do: busy?(ctx, n))
    if Enum.any?(r), do: disconnect(ctx, :a, :c)

    for n <- [:a, :c],
        do:
          call(ctx, n, :sys, :install, [:global_name_server, {:probe, &Probe.Agent.hook/3, nil}])

    Enum.uniq(r)
  end

  defp busy?(ctx, n) do
    gns = call(ctx, n, :erlang, :whereis, [:global_name_server])
    {_, r1} = call(ctx, n, :erlang, :process_info, [gns, :reductions])
    Process.sleep(100)
    {_, r2} = call(ctx, n, :erlang, :process_info, [gns, :reductions])
    r2 - r1 > 5_000
  end

  # The connection of a and c is cut when both have the other's last
  # message in front of them; :n is a process of `owner`.
  def last_message(ctx, owner, first) do
    ready(ctx)
    :yes = register(ctx, owner, :n, holder(ctx, owner))
    hold(ctx, :a, [{:exchange_ops, :c}])
    hold(ctx, :c, [{:exchange_ops, :a}])
    if first == :a, do: begin(ctx, :a, :c), else: begin(ctx, :c, :a)
    both(ctx, {:a, :c}, :exchange_ops)
    hold(ctx, :a, [{:resolved, :c}])
    hold(ctx, :c, [{:resolved, :a}])
    both(ctx, {:a, :c}, :resolved)
    disconnect(ctx, :a, :c)
  end
end

go = fn title, name, f ->
  rs =
    1..runs
    |> Task.async_stream(fn i -> {i, Probe.run([pop: true], f)} end,
      max_concurrency: 4,
      timeout: :infinity
    )
    |> Enum.map(fn {:ok, {i, r}} ->
      Probe.write(io, i, [case: name], r)
      r
    end)

  IO.puts("\n#### OTP #{Probe.otp()} #{title}")
  Case.table("result", for(r <- rs, do: r.result))
end

# 1. Nobody has the last message.
for {kind, owners} <- [lock_is_set: [:a], exchange_ops: [:a], exchange_ops: [:a, :c]] do
  go.(
    "1. both have the locks and are held in front of #{kind}, #{length(owners)} with a name; cut",
    {kind, owners},
    fn ctx ->
      Early.ready(ctx)
      for n <- owners, do: :yes = Probe.register(ctx, n, :n, Probe.holder(ctx, n))
      Probe.hold(ctx, :a, [{kind, :c}])
      Probe.hold(ctx, :c, [{kind, :a}])
      Early.begin(ctx, :a, :c)
      Early.both(ctx, {:a, :c}, kind)
      Case.disconnect(ctx, :a, :c)
      held = Early.linked(ctx, :a, :c)
      Probe.release(ctx, :a)
      [connected_both_held: held, when_a_goes_on: Early.linked(ctx, :a, :c)]
    end
  )
end

go.("1. a's locker still asks c for its lock; cut", :asking, fn ctx ->
  Early.ready(ctx)
  Probe.hold(ctx, :c, [{:set_lock, :a}])
  Probe.hold(ctx, :a, [{:nodedown, :c}])
  Early.begin(ctx, :a, :c, :c)
  Case.disconnect(ctx, :a, :c)
  [connected_both_held: Early.linked(ctx, :a, :c)]
end)

# 2. The connection to a third node. c lists a (or b does), and exchanges
# names with the other one.
for {x, e, y} <- [{:a, :c, :b}, {:c, :a, :b}] do
  go.(
    "2. #{e} lists #{x}; #{e} and #{y} are held in front of exchange_ops; #{e} - #{x} is cut",
    {:third, e, x},
    fn ctx ->
      Early.ready(ctx)
      Probe.connect(ctx, e, x, Probe.now())
      Probe.settle(ctx)
      Probe.hold(ctx, e, [{:exchange_ops, y}])
      Probe.hold(ctx, y, [{:exchange_ops, e}])
      Early.begin(ctx, e, y)
      Early.both(ctx, {e, y}, :exchange_ops)
      Case.disconnect(ctx, e, x)
      held = Early.linked(ctx, e, x)
      Probe.release(ctx, y)
      other = Early.linked(ctx, e, x, 1_000)
      Probe.release(ctx, e)

      [
        connected_both_held: held,
        when_other_goes_on: other,
        when_all_go_on: Early.linked(ctx, e, x)
      ]
    end
  )

  go.(
    "2. the same; #{y} has applied, #{e} is held in front of resolved",
    {:third_applied, e, x},
    fn ctx ->
      Early.ready(ctx)
      Probe.connect(ctx, e, x, Probe.now())
      Probe.settle(ctx)
      Probe.hold(ctx, e, [{:resolved, y}])
      Early.begin(ctx, e, y)
      true = Case.until(fn -> Case.held?(ctx, e, :resolved, y) end, 8_000)
      applied = Probe.Wait.knows(ctx, y, e)
      Case.disconnect(ctx, e, x)
      held = Early.linked(ctx, e, x)
      Probe.release(ctx, e)
      [applied: applied, connected_held: held, when_it_goes_on: Early.linked(ctx, e, x)]
    end
  )
end

go.(
  "2. c lists a; c's locker still asks b, and then a, for the lock; c - a is cut",
  :third_asking,
  fn ctx ->
    Early.ready(ctx)
    Probe.connect(ctx, :c, :a, Probe.now())
    Probe.settle(ctx)
    Probe.hold(ctx, :b, [{:set_lock, :c}])
    Early.begin(ctx, :c, :b, :b)
    Probe.hold(ctx, :c, [{:nodedown, :a}])
    Case.disconnect(ctx, :c, :a)
    before = Early.linked(ctx, :c, :a, 500)
    Probe.release(ctx, :b)
    [connected: before, when_b_has_answered: Early.linked(ctx, :c, :a)]
  end
)

# 3. A second cut while a message is kept.
go.(
  "3. both held in front of resolved; a program connects them; cut again",
  :twice_both,
  fn ctx ->
    Early.last_message(ctx, :a, :a)
    back = Case.link_now(ctx, :a, :c)
    Process.sleep(100)
    Case.disconnect(ctx, :a, :c)
    [connected_by_program: back, connected_both_held: Early.linked(ctx, :a, :c)]
  end
)

for owner <- [:a, :c], first <- [:a, :c] do
  go.(
    "3. a goes on, connected again, cut again, c is held; :n is of #{owner}, #{first}'s locker had asked",
    {:twice_one, owner, first},
    fn ctx ->
      Early.last_message(ctx, owner, first)
      Probe.release(ctx, :a)
      back = Early.linked(ctx, :a, :c, 1_500)
      unless back, do: Case.link_now(ctx, :a, :c)
      Process.sleep(100)
      Case.disconnect(ctx, :a, :c)
      held = Early.linked(ctx, :a, :c)
      Early.quiet(ctx)
      Probe.release(ctx, :c)
      then = Early.linked(ctx, :a, :c)
      endless = Early.endless(ctx)

      [
        connected_by_locker: back,
        after_second_cut_c_held: held,
        when_c_goes_on: then,
        servers_never_done: endless
      ]
    end
  )
end

IO.puts("raw log: " <> Probe.close(io))
