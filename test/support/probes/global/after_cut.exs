# What a name server still does with the messages that are in its mailbox
# when the connection is cut, for each message of an exchange of names.
#
# Needs OTP 27-29 and Elixir only. Three peers on 127.0.0.1, nothing in epmd;
# a random cookie for each run goes over the peers' standard input.
# Command:  elixir after_cut.exs [RUNS_PER_CASE]
#   (PROBE_LOGS=DIR: where the raw log goes; default: see the last line printed)
#   default RUNS: 5; about 4 min
# The server is held in front of one message, the connection is cut, and the
# server goes on 700 ms later. OTP's code is not changed. PART=1..5 in the
# environment runs one part.
#
# Expected (seen on 27.3.4.21, 28.5.0.11 and 29.2.1 unless said otherwise):
# each message is handled as ever, and the nodedown of the connection is the
# last of them. By the message in front of which the server was held:
#   init_connect           the node is pending, until the nodedown
#   set_lock               the lock is given; no names
#   lock_set, lock_is_set  no names
#   exchange               the resolvers run on it (the kill of c's process
#                          is sent); no names, since the `resolved` that has
#                          to follow is never sent
#   exchange_ops, with `resolved` behind it, and resolved
#                          the names are inserted and the node is listed;
#                          the nodedown takes the node out, the names stay
#   del_lock               the lock is given back
#   new_nodes (a third node, whose connection to the sender is cut)
#                          the names are inserted and the nodes listed. On
#                          29 the names are not when the message is still in
#                          the mailbox: the DOWN of the lock overtakes it
#   in_sync                no names
# What the server monitors, or locks, connects the nodes again. A name that
# the other node has unregistered in between is back on both after
# `resolved`. The unregistering waits for the held server where the other
# node has the larger of the two names and had not applied the exchange
# itself, in most runs; else it is done at once. (Both can happen: the lock
# is deleted on the held node too, over a connection that may not be made.)
# Part 4: b, which connects to a while c is held, lists a 1.5 s later in
# 6, 6 and 8 of 10 runs, or 1, 1 and 4 where a had not applied.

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
      :erlang.trace(gns, true, [:send, :monotonic_timestamp, {:tracer, tracer}])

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

        {:flush, from} ->
          send(from, :flushed)
          tracer(offset())

        _ ->
          tracer(o)
      end
    end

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
              wait()
              :ets.delete(:probe, :held)
              true

            false ->
              false
          end

        [] ->
          false
      end
    end

    defp match({k, n}, l),
      do: :erlang.element(1, l) == k and (n == :any or :erlang.element(2, l) == n)

    defp wait do
      receive do
      after
        1 -> :ok
      end

      if :ets.member(:probe, :hold), do: wait()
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
Probe.limit(3000)
runs = Probe.args(5)
io = Probe.open("after_cut")

# one message as the server took it, and what it changed
told = fn {_, _, _, l, reply, known, lock, names}, {k0, l0, n0} ->
  tag =
    case elem(l, 2) do
      t when t in [:ok, :stale] -> t
      t when is_tuple(t) and elem(t, 0) in [:ok, :stale] -> elem(t, 0)
      _ -> nil
    end

  {:"#{elem(l, 0)}/#{elem(l, 1)}", tag, if(elem(l, 0) in [:set_lock, :register], do: reply),
   [
     names: [in: names -- n0, out: n0 -- names],
     lists: [in: known -- k0, out: k0 -- known],
     locks: if(lock != l0, do: lock && elem(lock, 1), else: :same)
   ]}
end

nothing = [names: [in: [], out: []], lists: [in: [], out: []], locks: :same]

after_cut = fn r, site, what ->
  rows = for {^site, row} <- r.logs, is_list(elem(row, 5)), do: row

  case Enum.split_while(rows, &(not (elem(&1, 1) != 0 and elem(elem(&1, 3), 0) == what))) do
    {_, []} ->
      :not_held

    {before, rows} ->
      first =
        case List.last(before) do
          nil -> {[], nil, []}
          {_, _, _, _, _, k, l, n} -> {k, l, n}
        end

      {seen, _} =
        Enum.map_reduce(rows, first, fn row, st ->
          {told.(row, st), {elem(row, 5), elem(row, 6), elem(row, 7)}}
        end)

      # up to the end of the old connection, and only what does something
      {head, rest} =
        Enum.split_while(seen, &(not String.starts_with?(to_string(elem(&1, 0)), "nodedown")))

      [
        hd(seen)
        | for(x <- tl(head) ++ Enum.take(rest, 1), {_, _, _, did} = x, did != nothing, do: x)
      ]
  end
end

# prep: the nodes before; site, what, from: which message is held;
# cut: which connection; free: a node on which a name is given up while
# the server is held
one = fn ctx, prep, connect, {site, what, from}, {x, y}, again, free ->
  prep.(ctx)
  Probe.hold(ctx, site, [{what, from}])

  if connect,
    do: Probe.connect(ctx, elem(connect, 0), elem(connect, 1), Probe.now() + Probe.ms(10))

  held = Probe.wait_held(ctx, site, 5_000)
  Probe.cut(ctx, x, y, Probe.now())
  Process.sleep(100)
  if again, do: Probe.connect(ctx, x, y, Probe.now())

  if free,
    do: Probe.at(ctx, free, Probe.now(), {:op, :unregister}, {:global, :unregister_name, [:n]})

  Process.sleep(600)

  freed =
    if free do
      for {{:op, {:op, :unregister}}, _, t1, _} <- Probe.ask(ctx, free, :ops),
          do: if(t1, do: :done, else: :waits)
    end

  links = for n <- [:a, :b, :c], n != site, do: {n, Probe.call(ctx, n, :erlang, :nodes, [])}
  Probe.release(ctx, site)
  {held != nil, freed, links}
end

show = fn title, {site, what, _} = hold, prep, connect, cut, again, free ->
  rs =
    for i <- 1..runs do
      r = Probe.run([pop: true], fn ctx -> one.(ctx, prep, connect, hold, cut, again, free) end)
      Probe.write(io, i, [case: title, hold: hold, again: again], r)
      r
    end

  IO.puts(
    "\n#### OTP #{Probe.otp()}, #{title}: #{site} held before #{what}, #{inspect(cut)} cut#{if again, do: ", connected again"}"
  )

  for {{what_it_did, freed, calls, ends}, k} <-
        Probe.count(
          for r <- rs do
            {held, freed, _} = r.result

            calls =
              for {n, {_, _, _, {:resolver, name, p, q}, _, _, _, _}} <- r.logs,
                  do: {n, name, p, q}

            {if(held, do: after_cut.(r, site, what), else: :not_held), freed, calls,
             Probe.ends(r.final)
             |> then(fn {s, l} -> {s, Keyword.take(l, [:links, :names, :dead, :locked])} end)}
          end
        ) do
    IO.puts("  #{k} x")

    if is_list(what_it_did),
      do: for(x <- what_it_did, do: IO.puts("      #{inspect(x, limit: :infinity, width: 300)}")),
      else: IO.puts("      #{what_it_did}")

    IO.puts("      resolver: #{inspect(calls)}  unregister while it is held: #{inspect(freed)}")
    IO.puts("      end: #{inspect(ends, limit: :infinity, width: 300)}")
  end
end

both = fn ctx ->
  for {n, own} <- [a: :x, c: :z] do
    :yes = Probe.register(ctx, n, :n, Probe.holder(ctx, n))
    :yes = Probe.register(ctx, n, own, Probe.holder(ctx, n))
  end
end

only_a = fn ctx -> :yes = Probe.register(ctx, :a, :n, Probe.holder(ctx, :a)) end

if System.get_env("PART") in [nil, "1"] do
  for {site, other} <- [c: :a, a: :c],
      what <- [
        :init_connect,
        :set_lock,
        :lock_set,
        :lock_is_set,
        :exchange,
        :exchange_ops,
        :resolved,
        :del_lock
      ],
      do:
        show.("two nodes, both have n", {site, what, other}, both, {:a, :c}, {:a, :c}, false, nil)
end

# does the other node get its name back while the server is held
if System.get_env("PART") in [nil, "2"] do
  for {site, other} <- [c: :a, a: :c], what <- [:exchange, :resolved], again <- [false, true] do
    prep =
      if site == :c,
        do: only_a,
        else: fn ctx -> :yes = Probe.register(ctx, :c, :n, Probe.holder(ctx, :c)) end

    show.(
      "two nodes, #{other} has n and gives it up",
      {site, what, other},
      prep,
      {:a, :c},
      {:a, :c},
      again,
      other
    )
  end
end

# {b, x} are in sync, y joins x: b is told by x
if System.get_env("PART") in [nil, "3"] do
  for {x, y} <- [a: :c, c: :a] do
    prep = fn ctx ->
      Probe.mesh(ctx, [{:b, x}])
      :yes = Probe.register(ctx, y, :n, Probe.holder(ctx, y))
    end

    show.("b is told by #{x} of #{y}", {:b, :new_nodes, x}, prep, {x, y}, {x, :b}, false, nil)
    show.("b is told by #{x} of #{y}", {:b, :new_nodes, x}, prep, {x, y}, {x, :b}, true, nil)
    show.("b is told by #{x} of #{y}", {:b, :in_sync, y}, prep, {x, y}, {y, :b}, false, nil)
    # the end itself is late, b is told after that
    show.("b is told by #{x} of #{y}", {x, :resolved, y}, prep, {x, y}, {x, y}, false, nil)
  end
end

# a and c exchange names, c is held and a - c is cut; b connects to a while
# c is still held. Has a exchanged names with b by then?
if System.get_env("PART") in [nil, "4"] do
  for {what, had} <- [resolved: "a has applied", exchange_ops: "a has not applied"] do
    rs =
      for i <- 1..runs do
        r =
          Probe.run([pop: true], fn ctx ->
            only_a.(ctx)
            Probe.hold(ctx, :c, [{what, :a}])
            Probe.connect(ctx, :a, :c, Probe.now() + Probe.ms(10))
            held = Probe.wait_held(ctx, :c, 5_000)
            Process.sleep(50)
            Probe.cut(ctx, :a, :c, Probe.now())
            Process.sleep(100)
            Probe.connect(ctx, :b, :a, Probe.now())
            Process.sleep(1_500)

            listed = fn ->
              :peer.call(ctx.peers.b, :gen_server, :call, [:global_name_server, :get_known])
              |> Enum.map(fn
                {n, _} -> n
                n -> n
              end)
            end

            while_held = listed.()
            Probe.release(ctx, :c)
            Process.sleep(1_500)
            {held != nil, b_lists: while_held, and_later: listed.()}
          end)

        Probe.write(io, i, [case: had], r)
        r
      end

    IO.puts(
      "\n#### OTP #{Probe.otp()}, #{had} when a - c is cut, c held before #{what}, b connects to a"
    )

    for {r, k} <- Probe.count(for r <- rs, do: r.result), do: IO.puts("  #{k} x #{inspect(r)}")
  end
end

# The message itself is in the mailbox when the server goes on: b is held
# in front of a request of its own node, before a tells it of c. (Above
# the held message has been taken out already, and nothing overtakes it.)
if System.get_env("PART") in [nil, "5"] do
  for lost <- [false, true] do
    rs =
      for i <- 1..runs do
        r =
          Probe.run([pop: true], fn ctx ->
            Probe.mesh(ctx, [{:a, :b}])
            :yes = Probe.register(ctx, :b, :n, Probe.holder(ctx, :b), :notify_all_name)
            if lost, do: :yes = Probe.register(ctx, :a, :m, Probe.holder(ctx, :a))
            :yes = Probe.register(ctx, :c, :z, Probe.holder(ctx, :c))
            Probe.hold(ctx, :a, [{:resolved, :c}])
            Probe.connect(ctx, :a, :c, Probe.now() + Probe.ms(10))
            held = Probe.wait_held(ctx, :a, 5_000)
            Probe.hold(ctx, :b, [{:call, :b}])

            Probe.at(
              ctx,
              :b,
              Probe.now(),
              {:op, :ask},
              {:gen_server, :call, [:global_name_server, :get_synced]}
            )

            again = Probe.wait_held(ctx, :b, 5_000)
            Probe.release(ctx, :a)
            Process.sleep(60)
            Probe.cut(ctx, :a, :b, Probe.now())
            Process.sleep(100)
            Probe.release(ctx, :b)
            held != nil and again != nil
          end)

        Probe.write(io, i, [case: :mailbox], r)
        r
      end

    IO.puts("\n#### OTP #{Probe.otp()}, new_nodes from a is in b's mailbox when a - b is cut")

    for {seen, k} <-
          Probe.count(
            for(r <- rs, do: if(r.result, do: after_cut.(r, :b, :call), else: :not_held))
          ) do
      IO.puts("  #{k} x")

      if is_list(seen),
        do: for(x <- seen, do: IO.puts("      #{inspect(x, limit: :infinity, width: 300)}")),
        else: IO.puts("      #{seen}")
    end
  end
end

IO.puts("raw log: " <> Probe.close(io))
