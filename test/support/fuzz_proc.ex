defmodule GlaPlus.Fuzz.Proc do
  @moduledoc """
  Generated programs with several processes, for differential testing
  (see `GlaPlus.Fuzz`).

  A statement is one small protocol between a process and one or two
  processes it starts: a monitor or a link and the way the other ends,
  an exit signal and whether it is trapped, an alias and when it ends, a
  name, an ETS table and who may use it, a GenServer and how it stops.
  Every interaction is awaited (a message back, a `DOWN`), so that the
  statement has one result on the BEAM whatever the scheduler does; the
  model, which tries every order, must have that one and no other.

  Each statement runs in a process of its own (`isolated/1`), so flags,
  links, names and what is left in a mailbox do not reach the next one.
  Results have their pids, references and stack traces replaced
  (`norm/1`): those differ between the BEAM and the model by nature.
  """
  import StreamData

  @helpers ~S'''
    # the statement in a process of its own; what it gave, or how it ended
    def isolated(f) do
      {pid, ref} = spawn_monitor(fn -> exit({:value, f.()}) end)

      receive do
        {:DOWN, ^ref, :process, ^pid, {:value, v}} -> {:ok, norm(v)}
        {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, norm(reason)}
      end
    end

    def norm(x) when is_pid(x), do: :pid
    def norm(x) when is_reference(x), do: :ref
    def norm(x) when is_function(x), do: :fun
    def norm([{m, f, a, l} | _]) when is_atom(m) and is_atom(f) and is_list(l) and (is_list(a) or is_integer(a)), do: :stack
    def norm({reason, []}), do: {norm(reason), :stack}
    def norm({reason, [{m, f, a, l} | _]}) when is_atom(m) and is_atom(f) and is_list(l) and (is_list(a) or is_integer(a)), do: {norm(reason), :stack}
    def norm(x) when is_list(x), do: norm_list(x)
    def norm(%{__exception__: true, __struct__: s}), do: {:exception, s}
    def norm(%{} = m), do: m |> Map.to_list() |> norm_list() |> Map.new()
    def norm(x) when is_tuple(x), do: List.to_tuple(norm_list(Tuple.to_list(x)))
    def norm(x), do: x

    defp norm_list([h | t]), do: [norm(h) | norm_list(t)]
    defp norm_list([]), do: []

    # how a process ends
    def finish(:return), do: :returned
    def finish({:exit, r}), do: exit(r)
    def finish({:throw, r}), do: throw(r)
    def finish(:raise), do: raise("boom")
    def finish(:badarg), do: :erlang.error(:badarg)
    def finish(:badmatch), do: (fn x -> {:ok, _} = x end).(:no)

    # waits for {:go, _}, then ends that way
    def waiter(how) do
      receive do
        :go -> finish(how)
      end
    end

    def down(ref) do
      receive do
        {:DOWN, ^ref, :process, _pid, reason} -> reason
      end
    end

    defmodule Srv do
      use GenServer
      @outer __MODULE__ |> Module.split() |> Enum.drop(-1) |> Module.concat()
      def init(:refuse), do: :ignore
      def init({:stop, r}), do: {:stop, r}
      def init(n), do: {:ok, n}
      def handle_call(:get, _from, n), do: {:reply, n, n}
      def handle_call({:add, k}, _from, n), do: {:reply, :ok, n + k}
      def handle_call({:stop, r}, _from, n), do: {:stop, r, :stopping, n}
      def handle_call({:crash, how}, _from, _n), do: @outer.finish(how)
      def handle_call(:noreply, from, n) do
        GenServer.reply(from, :replied_by_hand)
        {:noreply, n}
      end
      def handle_cast({:add, k}, n), do: {:noreply, n + k}
      def handle_cast({:stop, r}, n), do: {:stop, r, n}
      def handle_info({:tell, pid}, n) do
        send(pid, {:told, n})
        {:noreply, n}
      end
    end
  '''

  def helpers, do: @helpers

  defp reason, do: member_of([":normal", ":boom", ":kill", ":shutdown", "{:shutdown, 1}", "7"])

  defp how do
    one_of([
      constant(":return"),
      map(reason(), &"{:exit, #{&1}}"),
      constant("{:throw, :ball}"),
      constant(":raise"),
      constant(":badarg"),
      constant(":badmatch")
    ])
  end

  defp bool, do: member_of(["true", "false"])

  defp fill(template, gens) do
    map(fixed_list(gens), fn args ->
      args
      |> Enum.with_index(1)
      |> Enum.reduce(template, fn {a, i}, t -> String.replace(t, "%#{i}", a) end)
    end)
  end

  @doc "One statement: a protocol with generated parameters, as source."
  def statement do
    one_of([
      # a monitored process and how it ends
      fill(
        "isolated(fn -> {_pid, ref} = spawn_monitor(fn -> finish(%1) end); down(ref) end)",
        [how()]
      ),
      # a linked process ends; the parent traps exits or not
      fill(
        """
        isolated(fn ->
          Process.flag(:trap_exit, %1)
          pid = spawn_link(fn -> waiter(%2) end)
          ref = Process.monitor(pid)
          send(pid, :go)
          reason = down(ref)
          got = receive do {:EXIT, ^pid, r} -> {:exit_message, r} after 0 -> :no_message end
          {reason, got}
        end)
        """,
        [bool(), how()]
      ),
      # an exit signal to a process that traps exits or not
      fill(
        """
        isolated(fn ->
          me = self()
          {pid, ref} = spawn_monitor(fn ->
            Process.flag(:trap_exit, %1)
            send(me, :ready)
            receive do
              {:EXIT, from, r} -> send(me, {:trapped, from == me, r})
              :stop -> :stopped
            end
          end)
          receive do :ready -> :ok end
          Process.exit(pid, %2)
          send(pid, :stop)
          reason = down(ref)
          got = receive do {:trapped, mine, r} -> {:trapped, mine, r} after 0 -> :not_trapped end
          {reason, got}
        end)
        """,
        [bool(), reason()]
      ),
      # a link taken away before the other ends
      fill(
        """
        isolated(fn ->
          pid = spawn_link(fn -> waiter(%1) end)
          ref = Process.monitor(pid)
          Process.unlink(pid)
          send(pid, :go)
          {down(ref), Process.alive?(self())}
        end)
        """,
        [how()]
      ),
      # a process linked to one that is already gone
      fill(
        """
        isolated(fn ->
          Process.flag(:trap_exit, %1)
          {pid, ref} = spawn_monitor(fn -> finish(%2) end)
          first = down(ref)
          linked = try do Process.link(pid) catch :error, r -> {:error, r} end
          got = receive do {:EXIT, ^pid, r} -> {:exit_message, r} after 0 -> :no_message end
          {first, linked, got}
        end)
        """,
        [bool(), how()]
      ),
      # a group leader of its own while something runs, then the old one
      fill(
        """
        isolated(fn ->
          me = self()
          old = Process.group_leader()
          proxy = spawn(fn -> waiter(%1) end)
          ref = Process.monitor(proxy)
          true = Process.group_leader(self(), proxy)
          spawn(fn -> send(me, {:child, Process.group_leader() == proxy}) end)
          child = receive do {:child, same} -> same end
          mine = Process.group_leader() == proxy
          true = Process.group_leader(self(), old)
          send(proxy, :go)
          {child, mine, Process.group_leader() == old, down(ref)}
        end)
        """,
        [how()]
      ),
      # a stream whose function sends, or waits for a message
      fill(
        """
        isolated(fn ->
          me = self()
          for i <- 1..3, do: send(me, {:ev, i})
          taken =
            Stream.repeatedly(fn -> receive do {:ev, i} -> i end end)
            |> Stream.map(fn i -> send(me, {:seen, i}); i * 2 end)
            |> Enum.take(%1)
          seen = Enum.map(taken, fn _ -> receive do {:seen, i} -> i end end)
          left = receive do {:ev, i} -> i after 0 -> :none end
          {taken, seen, left}
        end)
        """,
        [member_of(["1", "2", "3"])]
      ),
      # a monitor of a process that is already gone, and demonitor
      fill(
        """
        isolated(fn ->
          {pid, ref} = spawn_monitor(fn -> finish(%1) end)
          first = down(ref)
          again = Process.monitor(pid)
          second = down(again)
          third = Process.monitor(pid)
          gone = Process.demonitor(third, [:flush])
          {first, second, gone, receive do {:DOWN, _, _, _, _} -> :more after 0 -> :none end}
        end)
        """,
        [how()]
      ),
      # a grandchild ends; the child in between traps exits or not
      fill(
        """
        isolated(fn ->
          me = self()
          {child, ref} = spawn_monitor(fn ->
            Process.flag(:trap_exit, %1)
            {grand, gref} = spawn_monitor(fn -> waiter(%2) end)
            Process.link(grand)
            send(grand, :go)
            down(gref)
            # (one that traps exits waits for the message; one that does
            # not is gone by now, or the exit was a normal one)
            if %1 do
              receive do
                {:EXIT, ^grand, r} -> send(me, {:child_saw, r})
              end
            end
          end)
          reason = down(ref)
          _ = child
          {reason, receive do {:child_saw, r} -> {:saw, r} after 0 -> :saw_nothing end}
        end)
        """,
        [bool(), how()]
      ),
      # an alias: the message before or after the alias ends
      fill(
        """
        isolated(fn ->
          me = self()
          a = Process.alias()
          {pid, ref} = spawn_monitor(fn ->
            receive do :go -> :ok end
            send(a, :through_alias)
            send(me, :direct)
          end)
          if %1, do: Process.unalias(a)
          send(pid, :go)
          receive do :direct -> :ok end
          down(ref)
          still = Process.unalias(a)
          {still, receive do :through_alias -> :got after 0 -> :none end}
        end)
        """,
        [bool()]
      ),
      # a monitor with an alias
      fill(
        """
        isolated(fn ->
          me = self()
          pid = spawn(fn ->
            receive do {:hello, a} -> send(a, :first); send(a, :second); send(me, :direct) end
            waiter(%1)
          end)
          ref = Process.monitor(pid, alias: %2)
          send(pid, {:hello, ref})
          receive do :direct -> :ok end
          send(pid, :go)
          reason = down(ref)
          msgs = (fn f, acc -> receive do m when m in [:first, :second] -> f.(f, [m | acc]) after 0 -> Enum.reverse(acc) end end)
          {reason, msgs.(msgs, [])}
        end)
        """,
        # (not :reply_demonitor: the first message takes the monitor away,
        [
          how(),
          # and there is no DOWN to wait for)
          member_of([":explicit_unalias", ":demonitor"])
        ]
      ),
      # names
      fill(
        """
        isolated(fn ->
          me = self()
          first = try do Process.register(self(), %1) catch :error, r -> {:error, r} end
          again = try do Process.register(self(), %2) catch :error, r -> {:error, r} end
          {_pid, ref} = spawn_monitor(fn ->
            r = try do send(%3, :by_name); :sent catch :error, e -> {:error, e} end
            send(me, {:child, r, is_pid(Process.whereis(%3))})
          end)
          child = receive do {:child, r, found} -> {r, found} end
          down(ref)
          gone = try do Process.unregister(%1) catch :error, r -> {:error, r} end
          {first, again, child, gone, Process.whereis(%1), receive do :by_name -> :got after 0 -> :none end}
        end)
        """,
        [
          member_of([":fz_a", ":fz_b", ":undefined", "nil"]),
          member_of([":fz_a", ":fz_b"]),
          member_of([":fz_a", ":fz_b", ":fz_c"])
        ]
      ),
      # a name ends with its process
      fill(
        """
        isolated(fn ->
          me = self()
          {pid, ref} = spawn_monitor(fn ->
            Process.register(self(), :fz_n)
            send(me, :named)
            waiter(%1)
          end)
          receive do :named -> :ok end
          before = Process.whereis(:fz_n) == pid
          send(:fz_n, :go)
          reason = down(ref)
          after_ = try do send(:fz_n, :again); :sent catch :error, r -> {:error, r} end
          {before, reason, Process.whereis(:fz_n), after_}
        end)
        """,
        [how()]
      ),
      # an ETS table and who may use it
      fill(
        """
        isolated(fn ->
          me = self()
          t = :ets.new(:fz_t, [%1, %2])
          :ets.insert(t, [{1, :a}, {2, :b}, {1, :c}])
          {_pid, ref} = spawn_monitor(fn ->
            read = try do :ets.lookup(t, 1) catch :error, r -> {:error, r} end
            write = try do :ets.insert(t, {3, :child}) catch :error, r -> {:error, r} end
            send(me, {:child, read, write})
          end)
          child = receive do {:child, read, write} -> {read, write} end
          down(ref)
          {child, :ets.lookup(t, 1), :ets.lookup(t, 3), :ets.tab2list(t) |> Enum.sort(), :ets.info(t, :size)}
        end)
        """,
        [
          member_of([":set", ":ordered_set", ":bag", ":duplicate_bag"]),
          member_of([":public", ":protected", ":private"])
        ]
      ),
      # a table ends with its owner, or goes to an heir
      fill(
        """
        isolated(fn ->
          me = self()
          {pid, ref} = spawn_monitor(fn ->
            t = :ets.new(:fz_t, [:public] ++ %1)
            :ets.insert(t, {:k, 1})
            send(me, {:table, t})
            waiter(%2)
          end)
          t = receive do {:table, t} -> t end
          before = :ets.lookup(t, :k)
          send(pid, :go)
          reason = down(ref)
          after_ = try do :ets.lookup(t, :k) catch :error, r -> {:error, r} end
          transfer = receive do {:"ETS-TRANSFER", _, _, data} -> {:transfer, data} after 0 -> :none end
          {before, reason, after_, transfer}
        end)
        """,
        [member_of(["[]", "[{:heir, me, :inherited}]"]), how()]
      ),
      # a GenServer: calls, casts and the ways it stops
      fill(
        """
        isolated(fn ->
          Process.flag(:trap_exit, %1)
          {:ok, s} = GenServer.start_link(Srv, 1)
          ref = Process.monitor(s)
          :ok = GenServer.call(s, {:add, 2})
          GenServer.cast(s, {:add, 3})
          n = GenServer.call(s, :get)
          by_hand = GenServer.call(s, :noreply)
          stopped = try do GenServer.call(s, %2) catch :exit, r -> {:exit, r} end
          reason = down(ref)
          late = try do GenServer.call(s, :get) catch :exit, r -> {:exit, r} end
          {n, by_hand, stopped, reason, late, receive do {:EXIT, ^s, r} -> {:exit_message, r} after 0 -> :no_message end}
        end)
        """,
        [bool(), one_of([map(reason(), &"{:stop, #{&1}}"), map(how(), &"{:crash, #{&1}}")])]
      ),
      # a GenServer stopped from outside, or by a cast
      fill(
        """
        isolated(fn ->
          Process.flag(:trap_exit, true)
          {:ok, s} = GenServer.start_link(Srv, 5)
          ref = Process.monitor(s)
          send(s, {:tell, self()})
          told = receive do {:told, n} -> n end
          %1
          reason = down(ref)
          {told, reason, receive do {:EXIT, ^s, r} -> {:exit_message, r} after 0 -> :no_message end}
        end)
        """,
        [
          one_of([
            map(reason(), &"GenServer.cast(s, {:stop, #{&1}})"),
            map(reason(), &"GenServer.stop(s, #{&1})"),
            map(reason(), &"Process.exit(s, #{&1}); if(#{&1} == :normal, do: GenServer.stop(s))")
          ])
        ]
      ),
      # a start that does not give a process
      fill(
        """
        isolated(fn ->
          Process.flag(:trap_exit, %1)
          r = GenServer.start_link(Srv, %2)
          {r, receive do {:EXIT, _, why} -> {:exit_message, why} after 0 -> :no_message end}
        end)
        """,
        [bool(), one_of([constant(":refuse"), map(reason(), &"{:stop, #{&1}}")])]
      ),
      # a task and how it ends
      fill(
        """
        isolated(fn ->
          Process.flag(:trap_exit, %1)
          t = Task.async(fn -> finish(%2) end)
          ref = Process.monitor(t.pid)
          r = try do Task.await(t) catch :exit, e -> {:exit, e} end
          # (the task is gone before the mailbox is looked at)
          down(ref)
          {r, receive do {:EXIT, _, why} -> {:exit_message, why} after 0 -> :no_message end}
        end)
        """,
        [bool(), how()]
      ),
      # the process dictionary is a process's own
      fill(
        """
        isolated(fn ->
          me = self()
          Process.put(:k, %1)
          {_pid, ref} = spawn_monitor(fn -> send(me, {:child, Process.get(:k), Process.put(:k, 2), Process.get(:k)}) end)
          child = receive do {:child, a, b, c} -> {a, b, c} end
          down(ref)
          {child, Process.get(:k), Process.delete(:k), Process.get(:k, :default), Process.get_keys() |> Enum.sort()}
        end)
        """,
        [member_of(["1", ":v", "nil"])]
      )
    ])
  end

  @doc """
  Compares independent calls of `isolated/1` in small batches. Each must
  use only its own processes and relative times, without shared names,
  tables or peers. On the BEAM their waits can overlap. In the model the
  calls run in sequence under the quiet clock, sharing one timer budget.
  """
  def compare_isolated(programs, opts) do
    # Longer batches of zero-time actions cost more to explore than the
    # extra TLC starts save. With real waits, overlap up to eight of them.
    size = if Keyword.get(opts, :timer_fires, 0) > 0, do: 8, else: 4

    batches(programs, size, fn batch ->
      opts =
        opts
        |> Keyword.put(:parallel_beam, true)
        |> Keyword.update(:timer_fires, 0, &(&1 * length(batch)))

      compare(batch, opts)
    end)
  end

  # The same small bounds as one program. Each branch starts from
  # scratch, even when two protocols happen to use the same name.
  def compare_choices(programs, opts) do
    batches(programs, 4, &compare(&1, [choices: true] ++ opts))
  end

  @doc """
  Compares programs that reuse one registered name. Run each separately
  on the BEAM and as alternatives of a single choice in the model.
  """
  def compare_named(programs, name, opts) do
    batches(programs, 4, &compare(&1, [named: name] ++ opts))
  end

  defp batches(programs, size, run) do
    programs
    |> Enum.uniq()
    |> Enum.chunk_every(size)
    |> Enum.flat_map(fn batch ->
      results = run.(batch)
      true = length(results) == length(batch)
      Enum.zip(batch, results)
    end)
  end

  @doc "As `GlaPlus.Fuzz.compare/2`, for these statements."
  def compare(statements, opts \\ []) do
    count = if opts[:choices], do: 1, else: length(statements)

    GlaPlus.Fuzz.compare(statements,
      race: opts[:race] == true,
      parallel_beam: opts[:parallel_beam],
      named: opts[:named],
      choices: opts[:choices],
      # (`helpers:` more definitions for the generated module)
      helpers: @helpers <> Keyword.get(opts, :helpers, ""),
      # (time passes only when nothing else can happen: the 5 s of
      # Task.await/1 and of a call are not a second outcome)
      # (`async_signals: true`: the model then has more outcomes than the
      # one the BEAM shows, so ask with `race: true`)
      scenario: %{
        shared_ets: true,
        allow_crash: true,
        clock: :quiet,
        async_signals: opts[:async_signals] == true,
        # (`registry: :source`: Elixir's own Registry in place of the model)
        registry: Keyword.get(opts, :registry, :model)
      },
      bounds: %{
        max_spawns: Keyword.get(opts, :spawns, 4 * count + 1),
        max_mailbox: Keyword.get(opts, :mailbox, 6),
        # (`timer_fires:` how many timers of the program's own may fire)
        max_timer_fires: Keyword.get(opts, :timer_fires, 0),
        # (`call_timeouts:` how many calls and starts may time out)
        max_call_timeouts: Keyword.get(opts, :call_timeouts, 0)
      }
    )
  end
end
