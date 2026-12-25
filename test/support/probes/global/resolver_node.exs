# On which node does the resolver of a name conflict run, and what is lost
# when a connection goes at that point?
# (docs/STEP41.md, step 188)
#
# Needs OTP 27-29 and Elixir only. Three peers on 127.0.0.1, nothing in epmd;
# a random cookie for each run goes over the peers' standard input.
# Command:  elixir resolver_node.exs [RUNS_PER_CASE]
#   (PROBE_LOGS=DIR: where the raw log goes; default: the current directory)
#   default RUNS: 30
# OTP's code is not changed. a < b < c. The default resolver decides for the
# process on the smaller node.
#
# Expected (seen on 27.3.4.21, 28.5.0.11 and 29.2.1, 30 of 30 runs of each
# case on each):
#   1. a has a1, c has c1; cut when the resolver is done: it ran on a; c1 is
#      killed.
#   2. the same, and what a sends c is lost with the connection: the resolver
#      ran on a; both live, and each node keeps its own process under the
#      name; a unregisters: :ok.
#   3. a has c1, c has a1 (registered crosswise); cut when the resolver is
#      done: it ran on c; c1 is killed.
#   4. as 3, and a's call of the resolver on c is lost with the connection: no
#      resolver ran; both live; a's resolver process gives its server an
#      answer that is stale by then (it is behind the nodedown).
#   5. a has c1, b has b1; b and c are not connected when the resolver is done:
#      it ran on c, for the exchange of a and b; c1 is killed.
#   6. as 5, and a's call to c is lost with a - c: both live after it, and the
#      session of a and b goes on (its operations are :ok); once all are
#      connected again b1 has the name, and c1 is killed by a resolver on b.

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

defmodule Probe.Proxy do
  # The connections of the three nodes go through the script, which can keep
  # back what one node sends to another (hold/3) and then close the
  # connection (lose/3): what was kept is lost, as when a network fails.
  def start(ctx) do
    flow = :ets.new(:flow, [:public, :bag])

    for {x, p} <- ctx.peers, {y, q} <- ctx.peers, x != y do
      real = :peer.call(q, :persistent_term, :get, [:probe_port])
      me = self()

      spawn_link(fn ->
        {:ok, l} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
        {:ok, port} = :inet.port(l)
        send(me, {:port, x, y, port})
        accept(l, real, flow, x, y)
      end)

      receive do
        {:port, ^x, ^y, port} ->
          to = :"#{y}-#{ctx.id}"
          :ok = :peer.call(p, :persistent_term, :put, [{:probe_port_of, to}, port])
      end
    end

    Map.put(ctx, :flow, flow)
  end

  def hold(ctx, x, y), do: :ets.insert(ctx.flow, {:hold, x, y})

  def lose(ctx, x, y) do
    for pair <- [{x, y}, {y, x}], {_, s} <- :ets.take(ctx.flow, pair), do: :gen_tcp.close(s)
    :ets.delete(ctx.flow, :hold)
  end

  # (no new connection until then)
  def refuse(ctx), do: :ets.insert(ctx.flow, {:refuse, true})
  def allow(ctx), do: :ets.delete(ctx.flow, :refuse)

  defp accept(l, real, flow, x, y) do
    {:ok, s} = :gen_tcp.accept(l)

    if :ets.member(flow, :refuse),
      do: :gen_tcp.close(s),
      else: join(s, real, flow, x, y)

    accept(l, real, flow, x, y)
  end

  defp join(s, real, flow, x, y) do
    {:ok, t} = :gen_tcp.connect({127, 0, 0, 1}, real, [:binary, active: false, nodelay: true])
    :inet.setopts(s, nodelay: true)
    :ets.insert(flow, [{{x, y}, s}, {{x, y}, t}])
    spawn(fn -> pump(s, t, flow, x, y) end)
    spawn(fn -> pump(t, s, flow, y, x) end)
  end

  defp pump(s, t, flow, x, y) do
    with {:ok, data} <- :gen_tcp.recv(s, 0),
         :ok <- pass(flow, x, y, s),
         :ok <- :gen_tcp.send(t, data) do
      pump(s, t, flow, x, y)
    else
      _ ->
        :gen_tcp.close(s)
        :gen_tcp.close(t)
    end
  rescue
    ArgumentError -> :ok
  end

  # (a connection that is closed meanwhile sends nothing any more)
  defp pass(flow, x, y, s) do
    cond do
      :inet.port(s) |> elem(0) == :error -> :closed
      {:hold, x, y} in :ets.lookup(flow, :hold) -> Process.sleep(1) && pass(flow, x, y, s)
      true -> :ok
    end
  end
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
io = Probe.open("resolver_node")

defmodule Conflict do
  import Probe
  import Case

  # a and c have been connected before. Each registers :n while they are
  # apart. {the process a gives the name to, the one c gives it to}. The
  # registration of a process of the other node connects the two; the
  # lockers get no time until both nodes have the name.
  def two(ctx, who) do
    {pa, pc} = {holder(ctx, :a), holder(ctx, :c)}
    mesh(ctx, [{:a, :c}])
    for n <- [:a, :c], do: ask(ctx, n, :find_locker)
    apart(ctx)
    for n <- [:a, :c], do: ask(ctx, n, {:locker, :stop})
    {on_a, on_c} = if who == :own, do: {pa, pc}, else: {pc, pa}
    :yes = register(ctx, :a, :n, on_a)
    :yes = register(ctx, :c, :n, on_c)
    link_now(ctx, :a, :c)
    {pa, pc}
  end

  # c has the name and is connected to a, which has it from there. b has
  # it as well, and connects to a: a and b exchange their names.
  def three(ctx) do
    {pb, pc} = {holder(ctx, :b), holder(ctx, :c)}
    mesh(ctx, [{:a, :c}])
    :yes = register(ctx, :c, :n, pc)
    :yes = register(ctx, :b, :n, pb)
    {pb, pc}
  end

  def go(ctx), do: for(n <- [:a, :c], do: ask(ctx, n, {:locker, :go}))

  defp sent_names?(ctx, other) do
    gns = call(ctx, :a, :erlang, :whereis, [:global_name_server])
    {_, d} = call(ctx, :a, :erlang, :process_info, [gns, :dictionary])
    {{:wait_lock, long(ctx, other)}, :lock_is_set} in d
  end

  # a's server takes the other one's names when that one is done with its
  # own part, and what a sends to `to` from then on is kept. (The other
  # server is held first: a has sent its names before it gets those.)
  def keep_back(ctx, other, to) do
    true = until(fn -> held?(ctx, other, :lock_is_set, :a) end, 8_000)
    true = until(fn -> sent_names?(ctx, other) end, 8_000)
    hold(ctx, :a, [{:exchange, other}])
    release(ctx, other)
    true = until(fn -> held?(ctx, :a, :exchange, other) end, 8_000)
    true = until(fn -> waiting?(ctx, :a, :resolved, other) end, 8_000)
    Probe.Proxy.hold(ctx, :a, to)
    release(ctx, :a)
    Process.sleep(150)
  end

  # The connection of a and c fails, and they stay apart until a has given
  # the name up.
  def lost(ctx, pa, pc) do
    Probe.Proxy.refuse(ctx)
    Probe.Proxy.lose(ctx, :a, :c)
    true = until(fn -> not link(ctx, :a, :c) and not link(ctx, :c, :a) end, 5_000)
    Process.sleep(300)

    name =
      for n <- [:a, :c],
          do: {n, short(ctx, for({:n, p} <- call(ctx, n, Probe.Agent, :names, []), do: p))}

    r = [a1: alive(pa, ctx, :a), c1: alive(pc, ctx, :c), name: name]
    gives_up = call(ctx, :a, :global, :unregister_name, [:n])
    Probe.Proxy.allow(ctx)
    link_now(ctx, :a, :c)
    r ++ [unregister: gives_up]
  end

  # What a's server is told by its resolver after the registrations, by
  # the session it belongs to: {node, :ok}, or {node, :stale} (behind the
  # nodedown: dropped).
  def told(r) do
    r.logs
    |> Enum.drop_while(&(not match?({_, {_, _, _, {:register, _, {:n, _}}, _, _, _, _}}, &1)))
    |> Enum.flat_map(fn
      {:a, {_, _, _, {:exchange_ops, m, {tag, _, _}}, _, _, _, _}} -> [{m, tag}]
      _ -> []
    end)
  end
end

go = fn title, name, f ->
  rs =
    1..runs
    |> Task.async_stream(
      fn i -> {i, Probe.run([pop: true], fn ctx -> f.(Probe.Proxy.start(ctx)) end)} end,
      max_concurrency: 4,
      timeout: :infinity
    )
    |> Enum.map(fn {:ok, {i, r}} ->
      Probe.write(io, i, [case: name], r)
      r
    end)

  IO.puts("\n#### OTP #{Probe.otp()} #{title}")
  Case.table("where resolvers ran", for(r <- rs, do: Case.resolvers(r)))
  Case.table("result", for(r <- rs, do: r.result))
  Case.table("what a's resolvers told its server, by session", for(r <- rs, do: Conflict.told(r)))
  Case.table("in the end", for(r <- rs, do: Probe.ends(r.final)))
end

go.(
  "1. each has its own process; the connection is cut when the resolver is done",
  :own,
  fn ctx ->
    {pa, pc} = Conflict.two(ctx, :own)
    Probe.hold(ctx, :a, [{:exchange_ops, :c}])
    Conflict.go(ctx)
    true = Case.until(fn -> Case.held?(ctx, :a, :exchange_ops, :c) end, 8_000)
    Case.disconnect(ctx, :a, :c)
    Process.sleep(100)
    r = [a1: Case.alive(pa, ctx, :a), c1: Case.alive(pc, ctx, :c)]
    Probe.release(ctx, :a)
    r
  end
)

go.("2. as 1, and what a sends c is lost with the connection", :own_lost, fn ctx ->
  {pa, pc} = Conflict.two(ctx, :own)
  Probe.hold(ctx, :c, [{:lock_is_set, :a}])
  Conflict.go(ctx)
  Conflict.keep_back(ctx, :c, :c)
  Conflict.lost(ctx, pa, pc)
end)

go.("3. each has the other's process; cut when the resolver is done", :crossed, fn ctx ->
  {pa, pc} = Conflict.two(ctx, :crossed)
  Probe.hold(ctx, :a, [{:exchange_ops, :c}])
  Conflict.go(ctx)
  true = Case.until(fn -> Case.held?(ctx, :a, :exchange_ops, :c) end, 8_000)
  Case.disconnect(ctx, :a, :c)
  Process.sleep(100)
  r = [a1: Case.alive(pa, ctx, :a), c1: Case.alive(pc, ctx, :c)]
  Probe.release(ctx, :a)
  r
end)

go.(
  "4. as 3, and the call of the resolver on c is lost with the connection",
  :crossed_lost,
  fn ctx ->
    {pa, pc} = Conflict.two(ctx, :crossed)
    Probe.hold(ctx, :c, [{:lock_is_set, :a}])
    Conflict.go(ctx)
    Conflict.keep_back(ctx, :c, :c)
    Conflict.lost(ctx, pa, pc)
  end
)

go.("5. three nodes, a has c's process; b - c is cut when the resolver is done", :third, fn ctx ->
  {pb, pc} = Conflict.three(ctx)
  Probe.hold(ctx, :a, [{:exchange_ops, :b}])
  Case.link_now(ctx, :a, :b)
  true = Case.until(fn -> Case.held?(ctx, :a, :exchange_ops, :b) end, 8_000)
  linked = Case.link(ctx, :b, :c)
  Case.disconnect(ctx, :b, :c)
  Process.sleep(100)
  r = [b_c_connected: linked, b1: Case.alive(pb, ctx, :b), c1: Case.alive(pc, ctx, :c)]
  Probe.release(ctx, :a)
  r
end)

go.("6. as 5, and the call of the resolver on c is lost with a - c", :third_lost, fn ctx ->
  {pb, pc} = Conflict.three(ctx)
  Probe.hold(ctx, :b, [{:lock_is_set, :a}])
  Case.link_now(ctx, :a, :b)
  Conflict.keep_back(ctx, :b, :c)
  Probe.hold(ctx, :a, [{:resolved, :b}, {:nodedown, :c}])
  Probe.Proxy.lose(ctx, :a, :c)
  Process.sleep(100)
  r = [b1: Case.alive(pb, ctx, :b), c1: Case.alive(pc, ctx, :c)]
  Probe.release(ctx, :a)
  r
end)

IO.puts("raw log: " <> Probe.close(io))
