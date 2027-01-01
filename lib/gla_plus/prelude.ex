defmodule GlaPlus.Prelude do
  @moduledoc """
  Library functions as the model runs them: plain Elixir, translated like
  the scenario's own code, in place of an OTP function whose own source
  goes through machinery the model has no use for.

  Not meant to be called on the BEAM.
  """

  @doc """
  `GenServer.stop/3`. The caller monitors the server, sends the system
  request and waits for the server to end with the requested reason.
  The server answers before it runs `terminate/2`. For a remote server
  the request has its own monitor and the answer goes to its alias.

  With the scenario's clock the time spent on the request comes off
  the time left to wait for the server's exit. Without a clock either
  wait may time out.
  """
  def stop(server, reason, timeout) do
    mfa = {GenServer, :stop, [server, reason, timeout]}

    case GenServer.whereis(server) do
      nil ->
        exit({:noproc, mfa})

      pid when pid == self() ->
        exit({:calling_self, mfa})

      pid ->
        try do
          proc_stop(pid, reason, timeout)
        catch
          :exit, err -> exit({err, mfa})
        end
    end
  end

  @doc """
  `:gen_server.stop/1,3` and `:gen_statem.stop/1,3` (`gen:stop/3`): the
  same without the wrapping of the exit reason. A caller that stops
  itself finds out in `sys:terminate/3`.
  """
  def gen_stop(server, reason, timeout) do
    case gen_server_ref(server) do
      {:down, site} ->
        exit({:nodedown, site})

      {:ok, server} ->
        case GenServer.whereis(server) do
          nil -> exit(:noproc)
          pid -> proc_stop(pid, reason, timeout)
        end
    end
  end

  # The clauses of gen:do_for_proc/2 that GenServer.whereis/1 has not:
  # {X, node()} is X, whatever that is, and {_, Node} is a name of another
  # node, which only the monitor finds to be no name.
  defp gen_server_ref({:global, _} = server), do: {:ok, server}

  defp gen_server_ref({server, site}) when site == node() and not is_atom(server),
    do: gen_server_ref(server)

  defp gen_server_ref({_, site})
       when is_atom(site) and site != node() and node() == :nonode@nohost,
       do: {:down, site}

  defp gen_server_ref({server, site})
       when is_atom(site) and site != node() and not is_atom(server),
       do: :erlang.error(:badarg)

  defp gen_server_ref(server), do: {:ok, server}

  # proc_lib:stop/3
  # A timeout leaves the request with the server, which stops when
  # it gets to it.
  defp proc_stop(pid, reason, timeout) do
    if not (timeout == :infinity or (is_integer(timeout) and timeout >= 0)),
      do: GlaPlus.Prelude.stop_timeout()

    cond do
      pid == self() -> stop_self(pid, reason, timeout)
      is_pid(pid) and node(pid) == node() -> local_stop(pid, reason, timeout)
      true -> remote_stop(pid, reason, timeout)
    end
  end

  # (a monitor of the caller itself never says anything)
  defp stop_self(pid, reason, timeout) do
    if stop_waits(:calling_self, reason),
      do: await_stop(Process.monitor(pid), reason, timeout, GlaPlus.Prelude.stop_time()),
      else: exit({:calling_self, {:sys, :terminate, [pid, reason, timeout]}})
  end

  defp local_stop(pid, reason, timeout) do
    ref = Process.monitor(pid)
    started = GlaPlus.Prelude.stop_time()
    GlaPlus.Prelude.stop_request(pid, reason, ref)

    receive do
      {^ref, :ok} ->
        await_stop(ref, reason, timeout, started)

      {:DOWN, ^ref, _, _, :noproc} ->
        exit(:noproc)

      {:DOWN, ^ref, _, _, other} ->
        stop_unanswered(other, reason, {:sys, :terminate, [pid, reason, timeout]})
    after
      timeout ->
        # (the monitor goes, and an answer that comes later is dropped)
        GlaPlus.Prelude.give_up_request(ref)
        exit(:timeout)
    end
  end

  # proc_lib:stop/3 waits for its own monitor after sys:terminate.
  # The link may go between the system reply and the server's death.
  defp remote_stop(server, reason, timeout) do
    ref = Process.monitor(server)
    started = GlaPlus.Prelude.stop_time()

    case remote_request(server, reason, timeout) do
      :ok ->
        await_stop(ref, reason, timeout, started)

      {:error, error} when error in [:noproc, :timeout] ->
        Process.demonitor(ref, [:flush])
        exit(error)

      {:error, error} ->
        mfa = {:sys, :terminate, [server, reason, timeout]}

        if stop_waits(error, reason) do
          await_stop(ref, reason, timeout, started)
        else
          Process.demonitor(ref, [:flush])
          exit({error, mfa})
        end
    end
  end

  # The server ended before it answered sys:terminate. From OTP 28
  # proc_lib:stop/3 has `exit:{Reason, {sys, terminate, _}} ->
  # StopTimeout(Timeout)` and goes on to wait for its own monitor when the
  # reason is the one it asked for; OTP 27 has no such clause and exits
  # with what sys:terminate exited with.
  if String.to_integer(System.otp_release()) >= 28 do
    defp stop_waits(error, reason), do: error === reason
  else
    defp stop_waits(_error, _reason), do: false
  end

  # (on one node the model has one monitor for both: its DOWN message is
  # the one proc_lib:stop/3 would wait for)
  defp stop_unanswered(other, reason, mfa) do
    if stop_waits(other, reason), do: :ok, else: exit({other, mfa})
  end

  defp await_stop(ref, reason, timeout, started) do
    left =
      if timeout == :infinity do
        :infinity
      else
        elapsed = GlaPlus.Prelude.stop_time() - started

        # (proc_lib:stop/3 waits `after Timeout - Elapsed` and does not
        # look at the sign: past the deadline that is error:timeout_value)
        if elapsed > timeout, do: :erlang.error(:timeout_value), else: timeout - elapsed
      end

    receive do
      {:DOWN, ^ref, _, _, ^reason} -> :ok
      {:DOWN, ^ref, _, _, other} -> exit(other)
    after
      left ->
        Process.demonitor(ref, [:flush])
        exit(:timeout)
    end
  end

  # gen:do_call/4 uses a second monitor as the alias for the reply.
  defp remote_request(server, reason, timeout) do
    ref = :erlang.monitor(:process, server, [{:alias, :demonitor}])
    GlaPlus.Prelude.stop_request(server, reason, ref)

    receive do
      {[:alias | ^ref], :ok} ->
        Process.demonitor(ref, [:flush])
        :ok

      {:DOWN, ^ref, _, _, :noconnection} ->
        site = if is_pid(server), do: node(server), else: elem(server, 1)
        {:error, {:nodedown, site}}

      {:DOWN, ^ref, _, _, other} ->
        {:error, other}
    after
      timeout ->
        Process.demonitor(ref, [:flush])

        receive do
          {[:alias | ^ref], :ok} -> :ok
        after
          0 -> {:error, :timeout}
        end
    end
  end

  @doc """
  `:sys.terminate/2,3`: the request, and its answer. It does not wait for
  the process to be gone. After a timeout the request stays with the server.
  """
  def sys_terminate(name, reason),
    do: sys_request(name, reason, 5000, {:sys, :terminate, [name, reason]})

  def sys_terminate(name, reason, timeout),
    do: sys_request(name, reason, timeout, {:sys, :terminate, [name, reason, timeout]})

  defp sys_request(name, reason, timeout, mfa) do
    if not (timeout == :infinity or (is_integer(timeout) and timeout >= 0)),
      do: :erlang.error(:function_clause)

    case gen_server_ref(name) do
      {:down, site} ->
        exit({{:nodedown, site}, mfa})

      {:ok, name} ->
        where = if via_name(name), do: sys_where(name, mfa), else: GenServer.whereis(name)
        sys_ask(where, reason, timeout, mfa)
    end
  end

  defp sys_ask(server, reason, timeout, mfa) do
    case server do
      nil ->
        exit({:noproc, mfa})

      pid when pid == self() ->
        exit({:calling_self, mfa})

      pid when is_pid(pid) and node(pid) == node() ->
        ref = Process.monitor(pid)
        GlaPlus.Prelude.stop_request(pid, reason, ref)

        receive do
          {^ref, :ok} ->
            Process.demonitor(ref, [:flush])
            :ok

          {:DOWN, ^ref, _, _, other} ->
            exit({other, mfa})
        after
          timeout ->
            GlaPlus.Prelude.give_up_request(ref)
            exit({:timeout, mfa})
        end

      server ->
        case remote_request(server, reason, timeout) do
          :ok -> :ok
          {:error, other} -> exit({other, mfa})
        end
    end
  end

  @doc """
  A process that does nothing: what stands for the process of a registry
  or of a `:pg` scope (see `GlaPlus.Models`).
  """
  def idle do
    receive do
      # stopped as the gen_server it stands for would be (GenServer.stop,
      # sys:terminate): it answers and ends with the reason
      {:system, {from, tag}, {:terminate, reason}} ->
        send(from, {tag, :ok})
        exit(reason)

      # (started by the loser of a race for the name: not needed)
      :gla_idle_not_needed ->
        :ok
    end
  end

  @doc """
  The process a registry has its name on: the supervisor of Elixir's
  `Registry`. It traps exits and ends when the process that started it
  does, or when it is stopped; its partition goes first, with `:shutdown`.
  """
  def registry_sup(parent) do
    Process.flag(:trap_exit, true)

    receive do
      {:gla_go, ref} ->
        sup = self()
        part = spawn_link(fn -> registry_partition(sup, parent, ref) end)
        __MODULE__.registry_sup_loop(parent, part)

      # (started by the loser of a race for the name: not needed)
      :gla_idle_not_needed ->
        :ok
    end
  end

  @doc false
  def registry_sup_loop(parent, part) do
    receive do
      {:EXIT, ^parent, reason} ->
        __MODULE__.registry_stop_partition(part)
        exit(reason)

      # (Elixir's supervisor would start a new partition, with no entries)
      {:EXIT, ^part, _reason} ->
        __MODULE__.unsupported(:registry_partition_ended)

      {:EXIT, _other, _reason} ->
        __MODULE__.registry_sup_loop(parent, part)

      {:system, {from, tag}, {:terminate, reason}} ->
        __MODULE__.registry_stop_partition(part)
        send(from, {tag, :ok})
        exit(reason)
    end
  end

  @doc false
  def registry_stop_partition(part) do
    Process.exit(part, :shutdown)

    receive do
      {:EXIT, ^part, _} -> :ok
    end
  end

  @doc """
  The partition of a registry: the process that `register/3` links the
  caller to and returns. It traps exits (the end of a process that has
  keys is a message to it, and nothing more) and ends when the
  supervisor tells it to, or ends itself.
  """
  def registry_partition(sup, starter, ref) do
    Process.flag(:trap_exit, true)
    send(starter, {ref, self()})
    __MODULE__.registry_partition_loop(sup)
  end

  @doc false
  def registry_partition_loop(sup) do
    receive do
      {:EXIT, ^sup, reason} -> exit(reason)
      {:EXIT, _other, _reason} -> __MODULE__.registry_partition_loop(sup)
    end
  end

  @doc false
  # (a hash into one bucket; into more it is not modelled)
  def phash2(_term, 1), do: 0
  def phash2(_term, _range), do: __MODULE__.unsupported(:phash2)

  @doc false
  def module_concat(a, b) when (is_atom(a) or is_binary(a)) and (is_atom(b) or is_binary(b)) do
    prefix =
      case a do
        nil -> "Elixir"
        atom when is_atom(atom) -> concat_prefix(Atom.to_string(atom))
        bin when is_binary(bin) -> concat_prefix(bin)
      end

    case b do
      nil ->
        :erlang.binary_to_atom(prefix)

      atom when is_atom(atom) ->
        :erlang.binary_to_atom(prefix <> "." <> partial(Atom.to_string(atom)))

      bin when is_binary(bin) ->
        :erlang.binary_to_atom(prefix <> "." <> partial(bin))
    end
  end

  defp concat_prefix("Elixir"), do: "Elixir"
  defp concat_prefix("Elixir." <> _ = bin), do: bin
  defp concat_prefix(bin), do: "Elixir." <> partial(bin)

  defp partial("Elixir." <> bin), do: bin
  defp partial("." <> bin), do: bin
  defp partial(bin), do: bin

  @doc false
  def set_new(opts), do: set_from_list([], opts)

  @doc false
  def set_from_list(items, opts) do
    case :proplists.get_value(:version, opts, 2) do
      1 -> __MODULE__.unsupported(:sets_version_one)
      2 -> :sets.from_list(items)
    end
  end

  @doc false
  def binary_replace(subject, pattern, replacement)
      when is_binary(subject) and (is_binary(replacement) or is_function(replacement, 1)) do
    case :binary.match(subject, pattern) do
      :nomatch ->
        subject

      {offset, length} ->
        part = binary_part(subject, offset, length)
        value = if is_binary(replacement), do: replacement, else: replacement.(part)

        :erlang.iolist_to_binary([
          binary_part(subject, 0, offset),
          value,
          binary_part(subject, offset + length, byte_size(subject) - offset - length)
        ])
    end
  catch
    _, _ -> :erlang.error(:badarg)
  end

  def binary_replace(_, _, _), do: :erlang.error(:badarg)

  @doc false
  # (a library feature the model does not have: stops the check)
  def unsupported(_what), do: :erlang.nif_error(:model_only)

  @doc false
  # (kernel operations of GlaPlus.Models: the compiler answers them)
  for {name, arity} <- [
        rg_new: 3,
        rg_register: 3,
        rg_unregister: 2,
        rg_lookup: 2,
        rg_keys: 2,
        rg_count: 1,
        rg_own: 2,
        rg_set: 3,
        rg_meta: 2,
        rg_put_meta: 3,
        rg_whereis: 2,
        pg_new: 2,
        pg_join: 3,
        pg_leave: 3,
        pg_members: 2,
        pg_members_any: 2,
        pg_local: 2,
        pg_leave_strict: 3,
        pg_watch: 2,
        pg_unwatch: 2,
        pg_groups: 1,
        gl_retry_delays: 1,
        gn_register: 3,
        gn_replace: 3,
        gn_remove: 1,
        gn_lookup: 1,
        gn_names: 0,
        gn_sync: 0,
        gn_done: 0,
        gl_contact: 3,
        gl_reply: 1,
        gl_set: 2,
        gl_del: 2,
        gl_available: 2,
        alias_tag: 1,
        give_up_request: 1
      ] do
    args = Macro.generate_arguments(arity, __MODULE__)
    def unquote(name)(unquote_splicing(args)), do: :erlang.nif_error({:model_only, unquote(args)})
  end

  @doc false
  # (kernel operations: the compiler answers these calls itself)
  def stop_request(_pid, _reason, _ref), do: :erlang.nif_error(:model_only)
  @doc false
  def stop_time, do: :erlang.nif_error(:model_only)
  @doc false
  def stop_timeout, do: :erlang.nif_error(:model_only)

  @doc """
  `spawn_opt/2` with the options the model has.
  """
  def spawn_opt(fun, []), do: spawn(fun)
  def spawn_opt(fun, [:link]), do: __MODULE__.spawn_any(fun, :link)
  def spawn_opt(fun, [:monitor]), do: __MODULE__.spawn_any(fun, :monitor)
  def spawn_opt(fun, [:link, :monitor]), do: __MODULE__.spawn_link_monitor(fun)
  def spawn_opt(fun, [:monitor, :link]), do: __MODULE__.spawn_link_monitor(fun)

  def spawn_opt(_fun, opts) do
    validate_spawn_options(opts)
    __MODULE__.unsupported(:spawn_opt)
  end

  # Used on the BEAM for literal options, and in the model for computed
  # ones. Validate the entire list before refusing an unmodelled effect.
  @doc false
  def validate_spawn_options(opts) do
    if valid_spawn_options?(opts), do: :ok, else: :erlang.error(:badarg)
  end

  @doc false
  def valid_spawn_options?(opts), do: spawn_options(opts, 0, 0)

  # ERTS checks each option and compares the *last* heap sizes afterwards.
  # The configured minimum may be greater than the smallest possible heap.
  @smallest_heap hd(:erlang.system_info(:heap_sizes))
  @priority_signals String.to_integer(System.otp_release()) >= 28

  defp spawn_options([], min, max),
    do: max == 0 or (max >= min and max >= @smallest_heap)

  defp spawn_options([{:min_heap_size, n} | rest], _, max) when is_integer(n) and n >= 0,
    do: spawn_options(rest, n, max)

  defp spawn_options([{:max_heap_size, %{size: n} = opts} | rest], min, _)
       when is_integer(n) and n >= 0 do
    is_boolean(Map.get(opts, :kill, true)) and
      is_boolean(Map.get(opts, :error_logger, true)) and
      is_boolean(Map.get(opts, :include_shared_binaries, true)) and
      spawn_options(rest, min, n)
  end

  defp spawn_options([{:max_heap_size, n} | rest], min, _) when is_integer(n) and n >= 0,
    do: spawn_options(rest, min, n)

  defp spawn_options([option | rest], min, max),
    do: spawn_option(option) and spawn_options(rest, min, max)

  defp spawn_options(_, _, _), do: false

  defp spawn_option({:priority, v}), do: v in [:low, :normal, :high, :max]
  defp spawn_option({:async_dist, v}), do: is_boolean(v)
  defp spawn_option({:message_queue_data, v}), do: v in [:on_heap, :off_heap]

  # ERTS_MAX_NO_OF_SCHEDULERS. Whether a smaller positive id is available
  # depends on the VM. Never use the checker's scheduler count for this.
  defp spawn_option({:scheduler, n}), do: is_integer(n) and n >= 0 and n <= 1024

  defp spawn_option({key, n}) when key in [:fullsweep_after, :min_bin_vheap_size],
    do: is_integer(n) and n >= 0

  defp spawn_option({:link, opts}), do: @priority_signals and signal_options(opts, :link)
  defp spawn_option({:monitor, opts}), do: signal_options(opts, :monitor)
  defp spawn_option(option), do: option in [:link, :monitor]

  defp signal_options([], _), do: true

  defp signal_options([:priority | rest], kind),
    do: @priority_signals and signal_options(rest, kind)

  defp signal_options([{:tag, _} | rest], :monitor), do: signal_options(rest, :monitor)

  defp signal_options([{:alias, mode} | rest], :monitor),
    do:
      mode in [:explicit_unalias, :demonitor, :reply_demonitor] and signal_options(rest, :monitor)

  defp signal_options(_, _), do: false

  @doc false
  def spawn_link_monitor(_fun), do: :erlang.nif_error(:model_only)

  @doc """
  `Task.async_stream/3,5`: see `GlaPlus.Models.TaskStream`.
  """
  def task_async_stream(enum, fun, opts) when is_function(fun, 1) and is_list(opts),
    do: GlaPlus.Models.TaskStream.new(enum, fun, opts, :link)

  def task_async_stream_mfa(enum, mod, fun, args, opts),
    do: GlaPlus.Models.TaskStream.new(enum, fn x -> apply(mod, fun, [x | args]) end, opts, :link)

  @doc """
  `Task.Supervisor.async_stream/4,6` and `async_stream_nolink/4,6`.
  """
  def task_sup_stream(sup, enum, fun, opts, link) when is_function(fun, 1) do
    shutdown = Keyword.get(opts, :shutdown, 5000)

    if not ((is_integer(shutdown) and shutdown >= 0) or shutdown == :brutal_kill) do
      raise ArgumentError, ":shutdown must be either a positive integer or :brutal_kill"
    end

    GlaPlus.Models.TaskStream.new(enum, fun, opts, {sup, link, shutdown})
  end

  def task_sup_stream_mfa(sup, enum, mod, fun, args, opts, link),
    do: task_sup_stream(sup, enum, fn x -> apply(mod, fun, [x | args]) end, opts, link)

  @doc """
  `Process.sleep/1`, `:timer.sleep/1`: a receive that accepts nothing.
  """
  def timer_sleep(time) do
    receive do
      :gla_never_sent_to_a_sleeper -> :ok
    after
      time -> :ok
    end
  end

  def sleep(:infinity), do: receive(do: (:gla_never_sent_to_a_sleeper -> :ok))

  def sleep(time) when is_integer(time) and time >= 0 do
    receive do
      :gla_never_sent_to_a_sleeper -> :ok
    after
      time -> :ok
    end
  end

  @doc """
  ETS calls that come down to `select/2`, `select_delete/2` and
  `tab2list/1`. (`foldl/3` and `foldr/3` go over the table in the order
  of `tab2list/1`; for a table that is not ordered the BEAM's order is
  not specified.)
  """
  def ets_match(tab, pattern), do: :ets.select(tab, [{pattern, [], [:"$$"]}])

  def ets_match_delete(tab, pattern) do
    :ets.select_delete(tab, [{pattern, [], [true]}])
    true
  end

  def ets_select_count(tab, spec),
    do: tab |> :ets.select(spec) |> Enum.count(&(&1 == true))

  def ets_foldl(fun, acc, tab), do: :lists.foldl(fun, acc, :ets.tab2list(tab))
  def ets_foldr(fun, acc, tab), do: :lists.foldr(fun, acc, :ets.tab2list(tab))

  @doc """
  `Process.register/2`: the names Elixir refuses, then `register/2`.
  """
  def register(pid, name) when is_atom(name) and name not in [nil, false, true, :undefined] do
    :erlang.register(name, pid)
  catch
    # (as Elixir does: an ArgumentError with a message, not the bare badarg)
    :error, :badarg ->
      :erlang.error(
        ArgumentError.exception(
          "could not register the process: it is not alive, the name is already taken, or it has already been given another name"
        )
      )
  end

  @doc """
  `do_run/3` of `Regex` (a private function), the one place where `Regex` calls `:re.run/3`: the
  model's matcher, by the source of the expression.
  """
  def regex_do_run(%Regex{source: source, opts: opts}, string, options),
    do: GlaPlus.Models.Regex.run(source, opts, string, options)

  def regex_names(%Regex{source: source}), do: GlaPlus.Models.Regex.names(source)

  @doc "`:re.compile/2`, for `Regex.compile/2`: the pattern has to be one the model matches."
  def re_compile(source, opts) when is_binary(source) and is_list(opts) do
    :ok = GlaPlus.Models.Regex.check(source, opts)
    {:ok, :gla_re_pattern}
  end

  @doc """
  erpc:call uses the caller for a local call with no timeout. Otherwise
  a worker runs the job and ends with `exit({Ref, return, Value})`, or
  with the exception in that place (erpc:execute_call/4): the result is
  its exit reason, which the request's monitor reports, and which a
  process linked to the worker ends with. Giving up the monitor does not
  withdraw the request or stop a running worker.
  """
  def erpc_call(site, job, opts) when is_atom(site) and is_function(job, 0) do
    case erpc_options(opts) do
      {:infinity, false} when site == node() ->
        erpc_result(nil, erpc_execute(nil, job))

      {timeout, _} ->
        erpc_receive(erpc_send(site, job), timeout)
    end
  end

  def erpc_call(_, _, _), do: :erlang.error({:erpc, :badarg})

  if String.to_integer(System.otp_release()) >= 28 do
    defp erpc_options(opts) when is_map(opts) do
      always = Map.get(opts, :always_spawn, false)
      if not is_boolean(always), do: :erlang.error({:erpc, :badarg})
      {erpc_timeout(Map.get(opts, :timeout, :infinity)), always}
    end
  end

  defp erpc_options(timeout), do: {erpc_timeout(timeout), false}

  defp erpc_timeout(:infinity), do: :infinity
  defp erpc_timeout(n) when is_integer(n) and n >= 0, do: n
  defp erpc_timeout({:abs, d}) when is_integer(d), do: __MODULE__.unsupported(:erpc_timeout)
  defp erpc_timeout(_), do: :erlang.error({:erpc, :badarg})

  @doc false
  def reqids_new, do: %{}

  @doc false
  def reqids_size(col) when is_map(col), do: map_size(col)
  def reqids_size(_), do: :erlang.error({:erpc, :badarg})

  @doc false
  def reqids_add([tag | ref], label, col)
      when is_reference(tag) and is_reference(ref) and is_map(col) and not is_map_key(col, ref),
      do: Map.put(col, ref, [tag | label])

  def reqids_add(_, _, _), do: :erlang.error({:erpc, :badarg})

  @doc false
  def reqids_to_list(col) when is_map(col), do: request_list(Map.to_list(col), [])
  def reqids_to_list(_), do: :erlang.error({:erpc, :badarg})

  defp request_list([], acc), do: acc

  defp request_list([{ref, [tag | label]} | rest], acc)
       when is_reference(ref) and is_reference(tag),
       do: request_list(rest, [{[tag | ref], label} | acc])

  defp request_list(_, _), do: :erlang.error({:erpc, :badarg})

  @doc false
  def collection_send(site, job, label, col) when is_map(col),
    do: reqids_add(erpc_send(site, job), label, col)

  def collection_send(_, _, _, _), do: :erlang.error({:erpc, :badarg})

  @doc false
  def collection_wait(col, timeout, delete, wrap) when is_map(col) and is_boolean(delete) do
    time = erpc_timeout(timeout)

    if map_size(col) == 0 do
      :no_request
    else
      receive do
        {:DOWN, ref, :process, _, reason} when is_reference(ref) and is_map_key(col, ref) ->
          collection_result(col, ref, delete, wrap, reason)

        {:spawn_reply, ref, :error, reason} when is_reference(ref) and is_map_key(col, ref) ->
          collection_failure(col, ref, delete, reason)
      after
        time -> if wrap, do: :no_response, else: abandon_collection(reqids_to_list(col))
      end
    end
  end

  def collection_wait(_, _, _, _), do: :erlang.error({:erpc, :badarg})

  # receive_response abandons every remaining request, including those
  # retained after an earlier response with Delete = false.
  defp abandon_collection([]), do: :erlang.error({:erpc, :timeout})

  defp abandon_collection([{[_ | ref], _} | rest]) do
    unless Process.demonitor(ref, [:info]) do
      receive do
        {:DOWN, ^ref, :process, _, _} -> :ok
        {:spawn_reply, ^ref, :error, _} -> :ok
      after
        0 -> :ok
      end
    end

    abandon_collection(rest)
  end

  @doc false
  def collection_check(msg, col, delete) when is_map(col) and is_boolean(delete) do
    case msg do
      _ when map_size(col) == 0 ->
        :no_request

      {:DOWN, ref, :process, _, reason} when is_reference(ref) and is_map_key(col, ref) ->
        collection_result(col, ref, delete, true, reason)

      {:spawn_reply, ref, :error, reason} when is_reference(ref) and is_map_key(col, ref) ->
        collection_failure(col, ref, delete, reason)

      _ ->
        :no_response
    end
  end

  def collection_check(_, _, _), do: :erlang.error({:erpc, :badarg})

  defp collection_entry(col, ref, delete) do
    case Map.fetch!(col, ref) do
      [tag | label] when is_reference(tag) ->
        {tag, label, if(delete, do: Map.delete(col, ref), else: col)}

      _ ->
        :erlang.error({:erpc, :badarg})
    end
  end

  defp collection_failure(col, ref, delete, reason) do
    {_, label, remaining} = collection_entry(col, ref, delete)
    :erlang.error({{:erpc, reason}, label, remaining})
  end

  defp collection_result(col, ref, delete, wrap, reason) do
    {tag, label, remaining} = collection_entry(col, ref, delete)

    try do
      value = erpc_result(tag, reason)
      {if(wrap, do: {:response, value}, else: value), label, remaining}
    catch
      :throw, value -> throw({value, label, remaining})
      :exit, value -> exit({value, label, remaining})
      :error, value -> :erlang.error({value, label, remaining})
    end
  end

  @doc false
  def abcast(name, request), do: abcast([node() | Node.list()], name, request)

  def abcast(nodes, name, request) when is_list(nodes) and is_atom(name),
    do: abcast_send(nodes, name, {:"$gen_cast", request})

  defp abcast_send([], _, _), do: :abcast

  defp abcast_send([site | rest], name, msg) do
    try do
      send({name, site}, msg)
    catch
      _, _ -> :ok
    end

    abcast_send(rest, name, msg)
  end

  # gen_server:abcast/2,3 wants an atom for each node: do_abcast/3 has no
  # clause for anything else, when it comes to it (the nodes before it
  # have been sent the request). GenServer.abcast/3 ignores the badarg.
  @doc false
  def erl_abcast(name, request), do: erl_abcast([node() | Node.list()], name, request)

  def erl_abcast(nodes, name, request) when is_list(nodes) and is_atom(name),
    do: do_abcast(nodes, name, {:"$gen_cast", request})

  defp do_abcast([site | rest], name, msg) when is_atom(site) do
    abcast_send([site], name, msg)
    do_abcast(rest, name, msg)
  end

  defp do_abcast([], _, _), do: :abcast

  @doc false
  def rpc_call(site, job), do: rpc_call(site, job, :infinity)

  def rpc_call(site, job, timeout) do
    rpc_value(erpc_call(site, job, timeout))
  catch
    kind, reason -> rpc_error(kind, reason)
  end

  defp rpc_value({:EXIT, _} = value), do: {:badrpc, value}
  defp rpc_value(value), do: value
  defp rpc_error(:throw, value), do: rpc_value(value)

  defp rpc_error(:exit, {kind, reason}) when kind in [:exception, :signal],
    do: {:badrpc, {:EXIT, reason}}

  defp rpc_error(:error, {:exception, error, stack}), do: {:badrpc, {:EXIT, {error, stack}}}
  defp rpc_error(:error, {:erpc, :badarg}), do: :erlang.error(:badarg)
  defp rpc_error(:error, {:erpc, :noconnection}), do: {:badrpc, :nodedown}
  defp rpc_error(:error, {:erpc, :timeout}), do: {:badrpc, :timeout}
  defp rpc_error(:error, {:erpc, :notsup}), do: {:badrpc, :notsup}
  defp rpc_error(:error, {:erpc, reason}), do: {:badrpc, {:EXIT, reason}}
  defp rpc_error(:error, reason), do: :erlang.error(reason)
  defp rpc_error(:exit, reason), do: exit(reason)

  @doc false
  def rpc_async_call(site, job) do
    erpc_send(site, job)
  catch
    :error, {:erpc, :badarg} -> :erlang.error(:badarg)
  end

  @doc false
  def rpc_yield(key) do
    rpc_value(erpc_receive(key, :infinity))
  catch
    kind, reason -> rpc_error(kind, reason)
  end

  @doc false
  def rpc_nb_yield(key, timeout) do
    case erpc_wait(key, timeout) do
      :no_response -> :timeout
      {:response, value} -> {:value, rpc_value(value)}
    end
  catch
    kind, reason -> {:value, rpc_error(kind, reason)}
  end

  @doc false
  def rpc_cast(site, job) do
    :ok = erpc_cast(site, job)
    true
  catch
    :error, {:erpc, :badarg} -> :erlang.error(:badarg)
  end

  @doc false
  def rpc_multi(nodes, job), do: rpc_multi(nodes, job, :infinity)

  def rpc_multi(nodes, job, timeout) do
    rpc_answers(nodes, erpc_multi(nodes, job, timeout), [], [])
  catch
    :error, {:erpc, :badarg} -> :erlang.error(:badarg)
  end

  defp rpc_answers([], [], replies, bad), do: {:lists.reverse(replies), :lists.reverse(bad)}

  defp rpc_answers([site | rest], [{:error, {:erpc, why}} | answers], replies, bad)
       when why in [:timeout, :noconnection],
       do: rpc_answers(rest, answers, replies, [site | bad])

  defp rpc_answers([_ | rest], [{kind, value} | answers], replies, bad) do
    answer = if kind == :ok, do: rpc_value(value), else: rpc_error(kind, value)
    rpc_answers(rest, answers, [answer | replies], bad)
  end

  # erlang:spawn/2 takes a function of any arity, and a {Mod, Fun}: it is
  # applied to no arguments in the new process, which ends with badarity
  # (or badfun).
  @doc false
  def node_spawn(site, {mod, fun} = job) when is_atom(mod) and is_atom(fun),
    do: node_spawn(site, fn -> :erlang.error({:badfun, job}) end)

  def node_spawn(site, job) when is_atom(site) and is_function(job) do
    if site == node() do
      spawn(job)
    else
      ref = make_ref()
      caller = self()

      __MODULE__.erpc_request(
        site,
        fn ->
          send(caller, {ref, self()})
          job.()
        end,
        :spawn
      )

      receive do
        {^ref, pid} -> pid
      end
    end
  end

  def node_spawn(_, _), do: :erlang.error(:badarg)

  @doc false
  def erpc_send(site, job) when is_atom(site) and is_function(job, 0) do
    tag = make_ref()
    ref = __MODULE__.erpc_request(site, fn -> exit(erpc_execute(tag, job)) end, :monitor)
    [tag | ref]
  end

  def erpc_send(_, _), do: :erlang.error({:erpc, :badarg})

  @doc false
  def erpc_receive([tag | ref], timeout) when is_reference(tag) and is_reference(ref) do
    receive do
      {:DOWN, ^ref, :process, _, reason} -> erpc_result(tag, reason)
    after
      erpc_timeout(timeout) -> erpc_abandon(tag, ref)
    end
  end

  def erpc_receive(_, _), do: :erlang.error({:erpc, :badarg})

  # When demonitor loses the race, the answer can already be in the mailbox.
  defp erpc_abandon(tag, ref) do
    if Process.demonitor(ref, [:info]), do: :erlang.error({:erpc, :timeout})

    receive do
      {:DOWN, ^ref, :process, _, reason} -> erpc_result(tag, reason)
    after
      0 -> :erlang.error({:erpc, :badarg})
    end
  end

  defp erpc_abandon_tagged(tag, ref) do
    if Process.demonitor(ref, [:info]), do: :erlang.error({:erpc, :timeout})

    receive do
      {^tag, ^ref, :process, _, reason} -> erpc_result(tag, reason)
    after
      0 -> :erlang.error({:erpc, :timeout})
    end
  end

  @doc false
  def erpc_wait([tag | ref], timeout) when is_reference(tag) and is_reference(ref) do
    receive do
      {:DOWN, ^ref, :process, _, reason} -> {:response, erpc_result(tag, reason)}
    after
      erpc_timeout(timeout) -> :no_response
    end
  end

  def erpc_wait(_, _), do: :erlang.error({:erpc, :badarg})

  @doc false
  def erpc_check(msg, [tag | ref]) when is_reference(tag) and is_reference(ref) do
    case msg do
      {:DOWN, ^ref, :process, _, reason} -> {:response, erpc_result(tag, reason)}
      {:spawn_reply, ^ref, :error, reason} -> :erlang.error({:erpc, reason})
      _ -> :no_response
    end
  end

  def erpc_check(_, _), do: :erlang.error({:erpc, :badarg})

  defp erpc_execute(tag, job) do
    {tag, :return, job.()}
  catch
    :error, reason -> {tag, :error, reason, []}
    kind, reason -> {tag, kind, reason}
  end

  defp erpc_result(tag, {tag, :return, value}), do: value
  defp erpc_result(tag, {tag, :throw, value}), do: throw(value)
  defp erpc_result(tag, {tag, :exit, reason}), do: exit({:exception, reason})

  defp erpc_result(tag, {tag, :error, reason, stack}),
    do: :erlang.error({:exception, reason, stack})

  defp erpc_result(_, :noconnection), do: :erlang.error({:erpc, :noconnection})
  defp erpc_result(_, reason), do: exit({:signal, reason})

  # erpc:execute_cast/3: no monitor and no reply. The worker ends normally
  # with any value; an error is raised again as {exception, {Reason, Stack}}.
  # erpc:cast/2 looks at the node only (it is cast(N, erlang, apply, [Fun,
  # []])): a function of another arity, or no function, fails in the
  # worker.
  @doc false
  def erpc_cast(site, job) when is_atom(site) do
    worker = fn ->
      try do
        job.()
      catch
        :error, reason -> :erlang.error({:exception, {reason, []}})
      end
    end

    __MODULE__.erpc_request(site, worker, :none)
    :ok
  end

  def erpc_cast(_, _), do: :erlang.error({:erpc, :badarg})

  @doc false
  def erpc_request(_site, _job, _mode), do: :erlang.nif_error(:model_only)

  @doc """
  Like erpc:multicall, send all the requests before running at most one
  locally in the caller. Keep the order of the nodes, including repeats.

  The monitors have the call's reference as their tag (`{monitor, [{tag,
  Tag}]}`): their messages are `{Tag, ReqId, process, Pid, Reason}`, no
  `{'DOWN', ...}`. None is left when the call returns.
  """
  def erpc_multi(sites, job, opts) when is_list(sites) and is_function(job, 0) do
    {timeout, always} = erpc_options(opts)
    start = __MODULE__.stop_time()
    tag = make_ref()
    worker = fn -> exit(erpc_execute(tag, job)) end
    local = timeout == :infinity and not always
    {order, pending} = erpc_requests(sites, worker, tag, local, [], %{})

    replies =
      if :local in order, do: %{local: erpc_outcome(tag, erpc_execute(tag, job))}, else: %{}

    answers = erpc_collect(pending, tag, start, timeout, replies)
    erpc_order(order, answers, [])
  end

  def erpc_multi(_, _, _), do: :erlang.error({:erpc, :badarg})

  defp erpc_requests([], _, _, _, order, pending), do: {order, pending}

  defp erpc_requests([site | rest], job, tag, true, order, pending) when site == node(),
    do: erpc_requests(rest, job, tag, false, [:local | order], pending)

  defp erpc_requests([site | rest], job, tag, local, order, pending) when is_atom(site) do
    ref = __MODULE__.erpc_request(site, job, {:tag, tag})
    erpc_requests(rest, job, tag, local, [ref | order], Map.put(pending, ref, true))
  end

  defp erpc_requests(_, _, _, _, _, pending) do
    Enum.each(Map.keys(pending), fn ref -> Process.demonitor(ref, [:flush]) end)
    :erlang.error({:erpc, :badarg})
  end

  # Unlike gen_server:multi_call, erpc takes the next answer from
  # any of the workers, then puts the results in order at the end.
  defp erpc_collect(pending, _, _, _, replies) when map_size(pending) == 0, do: replies

  defp erpc_collect(pending, tag, start, timeout, replies) do
    left =
      if timeout == :infinity,
        do: :infinity,
        else: max(0, timeout - (__MODULE__.stop_time() - start))

    receive do
      {^tag, ref, :process, _, reason} when is_map_key(pending, ref) ->
        answers = Map.put(replies, ref, erpc_outcome(tag, reason))
        erpc_collect(Map.delete(pending, ref), tag, start, timeout, answers)
    after
      left -> erpc_abandon_all(Map.keys(pending), tag, replies)
    end
  end

  defp erpc_abandon_all([], _, replies), do: replies

  defp erpc_abandon_all([ref | rest], tag, replies) do
    answer =
      try do
        {:ok, erpc_abandon_tagged(tag, ref)}
      catch
        kind, reason -> {kind, reason}
      end

    erpc_abandon_all(rest, tag, Map.put(replies, ref, answer))
  end

  defp erpc_order([], _, acc), do: acc

  defp erpc_order([ref | rest], answers, acc),
    do: erpc_order(rest, answers, [Map.fetch!(answers, ref) | acc])

  defp erpc_outcome(tag, reason) do
    {:ok, erpc_result(tag, reason)}
  catch
    kind, value -> {kind, value}
  end

  @doc """
  Like mc_send and mc_recv in gen_server.erl: one alias and one timer
  for the whole call. The monitors have the alias as their tag
  (`monitor(process, {Name, Node}, [{tag, Alias}])`), so their messages
  are `{Alias, Mon, process, _, _}`. After a timeout mc_recv_tmo takes the
  monitors away without flush: where a server answered and then ended,
  the reply is taken and that message stays in the caller's mailbox.
  """
  def multi_call(name, request), do: multi_call([node() | Node.list()], name, request, :infinity)

  def multi_call(nodes, name, request, timeout)
      when is_list(nodes) and is_atom(name) and
             (timeout == :infinity or (is_integer(timeout) and timeout >= 0)) do
    tag = :erlang.alias()
    timer = if timeout != :infinity, do: :erlang.start_timer(timeout, self(), tag)
    pending = multi_requests(nodes, name, request, tag, timer, [])
    multi_replies(pending, tag, timer, [], [])
  end

  defp multi_requests([], _, _, _, _, acc), do: acc

  defp multi_requests([site | rest], name, request, tag, timer, acc) when is_atom(site) do
    dest = {name, site}
    ref = :erlang.monitor(:process, dest, [{:tag, tag}])
    from = {self(), [[:alias | tag] | ref]}
    __MODULE__.multi_send(dest, {:"$gen_call", from, request})
    multi_requests(rest, name, request, tag, timer, [{site, ref} | acc])
  end

  defp multi_requests(_, _, _, tag, timer, acc) do
    :erlang.unalias(tag)
    multi_cancel(timer, tag)
    multi_drain(acc, tag, [], [])
    :erlang.error(:badarg)
  end

  @doc false
  def multi_send(_dest, _msg), do: :erlang.nif_error(:model_only)

  defp multi_cancel(timer, tag) do
    if timer != nil and :erlang.cancel_timer(timer) == false do
      receive do: ({:timeout, ^timer, ^tag} -> :ok)
    end
  end

  defp multi_replies([], tag, timer, replies, bad) do
    multi_cancel(timer, tag)
    :erlang.unalias(tag)
    {replies, bad}
  end

  defp multi_replies([{site, ref} | rest] = pending, tag, timer, replies, bad) do
    receive do
      {[[:alias | ^tag] | ^ref], value} ->
        Process.demonitor(ref, [:flush])
        multi_replies(rest, tag, timer, [{site, value} | replies], bad)

      {^tag, ^ref, :process, _, _} ->
        multi_replies(rest, tag, timer, replies, [site | bad])

      {:timeout, ^timer, ^tag} when is_reference(timer) ->
        :erlang.unalias(tag)
        multi_drain(pending, tag, replies, bad)
    end
  end

  # A reply for an earlier node can already be in the mailbox.
  defp multi_drain([], _, replies, bad), do: {replies, bad}

  defp multi_drain([{site, ref} | rest], tag, replies, bad) do
    Process.demonitor(ref)

    receive do
      {[[:alias | ^tag] | ^ref], value} -> multi_drain(rest, tag, [{site, value} | replies], bad)
      {^tag, ^ref, :process, _, _} -> multi_drain(rest, tag, replies, [site | bad])
    after
      0 -> multi_drain(rest, tag, replies, [site | bad])
    end
  end

  @doc """
  `gen_server:send_request/2`: a call in two halves, as `gen.erl` has
  it. The request is `{'$gen_call', {self(), Ref}, Request}` with a
  monitor's reference; the reply arrives as a message for
  `wait_response/2`, `receive_response/2` or `check_response/2`.

  A server that is not a pid, a local name or a `:via` name stops the check.
  """
  def gs_send_request(server, request) when is_pid(server), do: gs_request(server, request)

  def gs_send_request(server, request) when is_atom(server) do
    case :erlang.whereis(server) do
      :undefined ->
        # (gen.erl: "make send_request async and fake a down message")
        ref = :erlang.make_ref()
        send(self(), {:DOWN, ref, :process, server, :noproc})
        ref

      pid ->
        gs_request(pid, request)
    end
  end

  def gs_send_request(server, request), do: via_send_request(server, request)

  defp gs_request(pid, request) do
    # (the monitor's alias: with the monitor it ends, by the reply, by
    # demonitor or by the DOWN, and a reply that is sent later is dropped)
    ref = :erlang.monitor(:process, pid, [{:alias, :demonitor}])
    __MODULE__.alias_tag(ref)
    send(pid, {:"$gen_call", {self(), [:alias | ref]}, request})
    ref
  end

  @doc "`gen_server:wait_response/2`: on a timeout the request stays open."
  def gs_wait_response(ref, timeout) when is_reference(ref) do
    receive do
      {[:alias | ^ref], reply} ->
        :erlang.demonitor(ref, [:flush])
        {:reply, reply}

      {:DOWN, ^ref, _, object, reason} ->
        {:error, {reason, object}}
    after
      gs_timeout(timeout) -> :timeout
    end
  end

  def gs_wait_response(_, _), do: __MODULE__.unsupported(:request_id_collection)

  @doc """
  `gen_server:receive_response/2`. After a timeout the request is given
  up: the monitor is taken away, a reply that has arrived in the
  meantime is still taken, and one that is sent later is dropped (on
  the BEAM the alias has ended with the monitor).
  """
  def gs_receive_response(ref, timeout) when is_reference(ref) do
    receive do
      {[:alias | ^ref], reply} ->
        :erlang.demonitor(ref, [:flush])
        {:reply, reply}

      {:DOWN, ^ref, _, object, reason} ->
        {:error, {reason, object}}
    after
      gs_timeout(timeout) ->
        __MODULE__.give_up_request(ref)

        receive do
          {[:alias | ^ref], reply} -> {:reply, reply}
        after
          0 -> :timeout
        end
    end
  end

  def gs_receive_response(_, _), do: __MODULE__.unsupported(:request_id_collection)

  @doc "`gen_server:check_response/2`: is this message the answer to that request?"
  def gs_check_response(message, ref) when is_reference(ref) do
    case message do
      {[:alias | ^ref], reply} ->
        :erlang.demonitor(ref, [:flush])
        {:reply, reply}

      {:DOWN, ^ref, _, object, reason} ->
        {:error, {reason, object}}

      _ ->
        :no_reply
    end
  end

  def gs_check_response(_, _), do: __MODULE__.unsupported(:request_id_collection)

  defp gs_timeout(:infinity), do: :infinity
  defp gs_timeout(ms) when is_integer(ms) and ms >= 0, do: ms
  defp gs_timeout(_), do: __MODULE__.unsupported(:absolute_timeout)

  @doc """
  `Agent.Server.get_initial_call/1`: what a crash report names as the
  agent's function. For a closure the BEAM has its module and generated
  name, which the model does not have; `{:erlang, :apply, 0}` stands
  for it. Only the process dictionary's `:"$initial_call"` sees it.
  """
  def agent_initial_call({mod, fun, args}), do: {mod, fun, length(args)}
  def agent_initial_call(fun) when is_function(fun, 0), do: {:erlang, :apply, 0}

  @doc """
  `erlang:iolist_to_iovec/1`. The BEAM gives the bytes as one binary as
  long as no binary in the data is large (512 bytes are still joined,
  1000 are a binary of their own; measured on OTP 28), and `[]` for no
  bytes. Above 512 bytes in all the model stops.
  """
  def iolist_to_iovec(data) do
    bin = :erlang.iolist_to_binary(data)

    cond do
      bin == "" -> []
      byte_size(bin) > 512 -> __MODULE__.unsupported(:iovec_of_large_binaries)
      true -> [bin]
    end
  end

  @doc "`=~`"
  def match_op(left, "") when is_binary(left), do: true

  def match_op(left, right) when is_binary(left) and is_binary(right),
    do: :binary.match(left, right) != :nomatch

  def match_op(left, right) when is_binary(left), do: Regex.match?(right, left)

  @doc "`String.match?/2`, `replace/3,4` and `split/2,3` with a regular expression."
  def string_match(string, regex) when is_binary(string), do: Regex.match?(regex, string)

  # (a function of another arity: String.replace refuses it, Regex.replace
  # has functions of more arguments)
  def string_replace(_string, _pattern, replacement)
      when not (is_binary(replacement) or is_function(replacement, 1)),
      do: :erlang.error(:function_clause)

  def string_replace(string, %Regex{} = regex, replacement),
    do: Regex.replace(regex, string, replacement)

  def string_replace(string, pattern, replacement),
    do: String.replace(string, pattern, replacement)

  def string_replace(_string, _pattern, replacement, _options)
      when not (is_binary(replacement) or is_function(replacement, 1)),
      do: :erlang.error(:function_clause)

  def string_replace(string, %Regex{} = regex, replacement, options),
    do: Regex.replace(regex, string, replacement, options)

  def string_replace(string, pattern, replacement, options) do
    if options == [] or options == [global: true],
      do: String.replace(string, pattern, replacement),
      else: __MODULE__.unsupported(:string_replace_options)
  end

  def string_split(string, %Regex{} = regex), do: Regex.split(regex, string)
  def string_split(string, pattern), do: String.split(string, pattern)

  def string_split(string, %Regex{} = regex, options), do: Regex.split(regex, string, options)
  def string_split(string, pattern, options), do: String.split(string, pattern, options)

  # (asked of the Elixir this is compiled with: the change came with
  # 1.20.5 and with 1.19.5)
  @uri_port_range URI.parse("x://h:65536").port == nil

  @doc """
  `URI.parse/1`, which Elixir writes with two regular expressions, without
  them: the same parts, taken byte by byte.

      ^(([a-z][a-z0-9\+\-\.]*):)?(//([^/?#]*))?([^?#]*)(\?([^#]*))?(#(.*))?   (i)
      (^(.*)@)?(\[[a-zA-Z0-9:.]*\]|[^:]*)(:(\d*))?

  (`.` stops at a line feed, as it does there.)
  """
  def uri_parse(%URI{} = uri), do: uri

  def uri_parse(string) when is_binary(string) do
    {scheme, rest} = uri_scheme(string)

    {authority, rest} =
      case rest do
        "//" <> more ->
          {a, rest} = uri_until(more, "", [?/, ??, ?#])
          {"//" <> a, rest}

        _ ->
          {"", rest}
      end

    {path, rest} = uri_until(rest, "", [??, ?#])

    {query, rest} =
      case rest do
        "?" <> more -> uri_until(more, "", [?#])
        _ -> {nil, rest}
      end

    fragment =
      case rest do
        "#" <> more -> more |> uri_until("", [?\n]) |> elem(0)
        _ -> nil
      end

    {authority, userinfo, host, port} = uri_authority(authority)

    port =
      case port && uri_drop(port, ?0) do
        nil ->
          scheme && uri_default_port(scheme)

        "" ->
          0

        port when byte_size(port) <= 6 or not @uri_port_range ->
          uri_port(:erlang.binary_to_integer(port))

        _ ->
          nil
      end

    %URI{
      scheme: scheme,
      path: if(path == "", do: nil, else: path),
      query: query,
      fragment: fragment,
      authority: authority,
      userinfo: userinfo,
      host: host,
      port: port
    }
  end

  # (in newer Elixirs a port above 65535 is nil; before, it is the
  # number that was written)
  if @uri_port_range do
    defp uri_port(n) when n > 65535, do: nil
  end

  defp uri_port(n), do: n

  @doc "`URI.default_port/1`, for the schemes Elixir starts with."
  def uri_default_port("ftp"), do: 21
  def uri_default_port("http"), do: 80
  def uri_default_port("https"), do: 443
  def uri_default_port("ldap"), do: 389
  def uri_default_port("sftp"), do: 22
  def uri_default_port("tftp"), do: 69
  def uri_default_port("ws"), do: 80
  def uri_default_port("wss"), do: 443
  def uri_default_port(scheme) when is_binary(scheme), do: nil

  defp uri_scheme(<<c, rest::binary>> = string)
       when (c >= ?a and c <= ?z) or (c >= ?A and c <= ?Z) do
    case uri_scheme(rest, <<uri_lower(c)>>) do
      nil -> {nil, string}
      found -> found
    end
  end

  defp uri_scheme(string), do: {nil, string}

  defp uri_scheme(<<?:, rest::binary>>, acc), do: {acc, rest}

  defp uri_scheme(<<c, rest::binary>>, acc)
       when (c >= ?a and c <= ?z) or (c >= ?A and c <= ?Z) or (c >= ?0 and c <= ?9) or
              c == ?+ or c == ?- or c == ?.,
       do: uri_scheme(rest, <<acc::binary, uri_lower(c)>>)

  defp uri_scheme(_, _), do: nil

  defp uri_lower(c) when c >= ?A and c <= ?Z, do: c + 32
  defp uri_lower(c), do: c

  # what comes before the first of the bytes in `stops`, and what is left
  defp uri_until(<<c, rest::binary>> = all, acc, stops) do
    if c in stops, do: {acc, all}, else: uri_until(rest, <<acc::binary, c>>, stops)
  end

  defp uri_until(<<>>, acc, _stops), do: {acc, ""}

  defp uri_authority(""), do: {nil, nil, nil, nil}
  defp uri_authority("//"), do: {"", nil, "", nil}

  defp uri_authority("//" <> authority) do
    {userinfo, rest} =
      case uri_last_at(authority, 0, nil) do
        nil ->
          {nil, authority}

        at ->
          {uri_nilify(binary_part(authority, 0, at)),
           binary_part(authority, at + 1, byte_size(authority) - at - 1)}
      end

    {host, rest} =
      case uri_bracketed(rest) do
        nil -> uri_until(rest, "", [?:])
        found -> found
      end

    port =
      case rest do
        ":" <> more -> uri_nilify(uri_digits(more, ""))
        _ -> nil
      end

    host = if host != "", do: host |> uri_drop(?[) |> uri_drop_last(?])
    {authority, userinfo, host, port}
  end

  defp uri_nilify(""), do: nil
  defp uri_nilify(other), do: other

  # where the last @ of the first line is
  defp uri_last_at(<<?\n, _::binary>>, _i, last), do: last
  defp uri_last_at(<<?@, rest::binary>>, i, _last), do: uri_last_at(rest, i + 1, i)
  defp uri_last_at(<<_, rest::binary>>, i, last), do: uri_last_at(rest, i + 1, last)
  defp uri_last_at(<<>>, _i, last), do: last

  defp uri_bracketed(<<?[, rest::binary>>), do: uri_bracketed(rest, "[")
  defp uri_bracketed(_), do: nil

  defp uri_bracketed(<<?], rest::binary>>, acc), do: {<<acc::binary, ?]>>, rest}

  defp uri_bracketed(<<c, rest::binary>>, acc)
       when (c >= ?a and c <= ?z) or (c >= ?A and c <= ?Z) or (c >= ?0 and c <= ?9) or
              c == ?: or c == ?.,
       do: uri_bracketed(rest, <<acc::binary, c>>)

  defp uri_bracketed(_, _), do: nil

  defp uri_digits(<<c, rest::binary>>, acc) when c >= ?0 and c <= ?9,
    do: uri_digits(rest, <<acc::binary, c>>)

  defp uri_digits(_, acc), do: acc

  defp uri_drop(<<c, rest::binary>>, c), do: uri_drop(rest, c)
  defp uri_drop(bin, _c), do: bin

  defp uri_drop_last(bin, c) do
    n = byte_size(bin)

    if n > 0 and :binary.at(bin, n - 1) == c,
      do: uri_drop_last(binary_part(bin, 0, n - 1), c),
      else: bin
  end

  @doc false
  # (at the end of the file: traces show the lines of the functions above)
  # spawn_opt/2 with a tagged monitor; the mode is {:tag, tag} or
  # {:tag, tag, :link}
  def spawn_tagged(_fun, _mode), do: :erlang.nif_error(:model_only)

  @doc false
  # spawn_opt/2 with :link or :monitor: unlike spawn_monitor/1 (and
  # spawn_link/1 of OTP 29) it takes a function of any arity
  def spawn_any(_fun, _mode), do: :erlang.nif_error(:model_only)

  @doc false
  # The application environment (app_env: of the scenario, `pairs`).
  # Application's functions want an atom for the application, those of
  # :application take any term.
  def app_env(app, _key, _default, _kind, true, _pairs) when not is_atom(app),
    do: __MODULE__.unsupported(:app_env)

  def app_env(app, key, default, kind, _elixir, pairs) do
    case {:lists.keyfind({app, key}, 1, pairs), kind} do
      {{_, value}, k} when k in [:default, :fetch!] -> value
      {{_, value}, _} -> {:ok, value}
      {false, :default} -> default
      {false, :erlang} -> :undefined
      {false, :fetch} -> :error
      {false, :fetch!} -> __MODULE__.unsupported(:app_env)
    end
  end

  # ---- names {:via, module, name}
  #
  # What gen.erl, gen_server.erl, gen_statem.erl and GenServer do with a
  # name of a module of the scenario: they call its functions, and so does
  # this, in the same process and in the same order. (Names of Registry are
  # the kernel's. The compiler puts a call of one of these next to every use
  # of a name that can be such a tuple; the table is in docs/STEP41.md, step
  # 213.)

  @doc false
  # (the compiler answers it: true, or the check stops because the scenario
  # has no such function of `mod`, which `use` calls)
  def via_known(_mod, _function, _use), do: :erlang.nif_error(:model_only)

  @doc false
  # (the start of a server whose name was looked up: the kernel's operation)
  def via_spawn(_mod, _arg, _opts, _link), do: :erlang.nif_error(:model_only)
  @doc false
  def via_spawn(_mod, _arg, _opts, _link, _name), do: :erlang.nif_error(:model_only)

  @doc false
  # (a call of a pid whose exit reason names what the caller called)
  def via_call_pid(_pid, _request, _timeout, _mfa), do: :erlang.nif_error(:model_only)

  defp via_name({:via, mod, _}) when mod != Registry, do: true
  defp via_name(_), do: false

  @doc "`GenServer.whereis/1` of a `:via` name."
  def via_whereis({:via, mod, name}) do
    __MODULE__.via_known(mod, :"whereis_name/1", :"a lookup")

    case mod.whereis_name(name) do
      pid when is_pid(pid) -> pid
      :undefined -> nil
    end
  end

  # sys:terminate/2,3: the callback runs inside gen:call/4, so what it exits
  # with is what the call exits with
  defp sys_where({:via, _, _} = name, mfa) do
    GenServer.whereis(name)
  catch
    :exit, reason -> exit({reason, mfa})
  end

  @doc """
  A call of a `:via` name. `mfa` is the call as its exit reason has it.
  `GenServer` asks `whereis/1` first, outside of its `try`; the other two
  ask inside `gen:call/4`: `gen_server` has a `catch` around it, which takes
  errors and throws too, `gen_statem` catches exits.
  """
  def via_call(server, request, timeout, {api, _, _} = mfa) do
    cond do
      # (the kernel says what a timeout that is none does)
      not via_timeout(api, timeout) ->
        __MODULE__.via_call_pid(server, request, timeout, mfa)

      api == GenServer ->
        case via_whereis(server) do
          nil -> exit({:noproc, mfa})
          pid -> __MODULE__.via_call_pid(pid, request, timeout, mfa)
        end

      true ->
        case via_where(server, :"a call") do
          {:ok, pid} when is_pid(pid) -> via_erl_call(pid, request, timeout, mfa)
          {:ok, :undefined} -> exit({:noproc, mfa})
          {:ok, other} -> via_failed(api, :error, {:case_clause, other}, mfa)
          {kind, reason} -> via_failed(api, kind, reason, mfa)
        end
    end
  end

  defp via_timeout(:gen_statem, {kind, time}) when kind in [:clean_timeout, :dirty_timeout],
    do: via_timeout(:gen_server, time)

  defp via_timeout(_, time), do: time == :infinity or (is_integer(time) and time >= 0)

  defp via_where({:via, mod, name}, use) do
    __MODULE__.via_known(mod, :"whereis_name/1", use)

    try do
      {:ok, mod.whereis_name(name)}
    catch
      kind, reason -> {kind, reason}
    end
  end

  # (gen:do_for_proc/2: "a nodedown not yet detected by global, pretend that
  # it was")
  defp via_erl_call(pid, request, timeout, mfa) do
    __MODULE__.via_call_pid(pid, request, timeout, mfa)
  catch
    :exit, {{:nodedown, site}, ^mfa} when site == node(pid) -> exit({:noproc, mfa})
  end

  defp via_failed(_, :exit, reason, mfa), do: exit({reason, mfa})
  # (the stack trace is empty in the model)
  defp via_failed(:gen_server, :error, reason, mfa), do: exit({{reason, []}, mfa})
  defp via_failed(:gen_server, :throw, {:ok, value}, _mfa), do: value
  defp via_failed(:gen_server, :throw, {:EXIT, reason}, mfa), do: exit({reason, mfa})
  defp via_failed(:gen_server, :throw, value, _mfa), do: :erlang.error({:case_clause, value})
  defp via_failed(:gen_statem, :error, reason, _mfa), do: :erlang.error(reason)
  defp via_failed(:gen_statem, :throw, value, _mfa), do: throw(value)

  @doc "A cast to a `:via` name: whatever the module's `send/2` does, it is `:ok`."
  def via_cast({:via, mod, name}, request) do
    __MODULE__.via_known(mod, :"send/2", :"a cast")

    try do
      mod.send(name, {:"$gen_cast", request})
      :ok
    catch
      _, _ -> :ok
    end
  end

  # gen:send_request/3: an exit becomes the message of a monitor
  defp via_send_request({:via, mod, _} = server, request) when mod != Registry do
    case via_where(server, :":gen_server.send_request") do
      {:ok, pid} when is_pid(pid) -> gs_request(pid, request)
      {:ok, :undefined} -> via_no_request(server, :noproc)
      {:ok, other} -> :erlang.error({:case_clause, other})
      {:exit, reason} -> via_no_request(server, reason)
      {:error, reason} -> :erlang.error(reason)
      {:throw, value} -> throw(value)
    end
  end

  defp via_send_request(_server, _request), do: __MODULE__.unsupported(:send_request_server)

  defp via_no_request(server, reason) do
    ref = :erlang.make_ref()
    send(self(), {:DOWN, ref, :process, server, reason})
    ref
  end

  @doc """
  A start with a `:via` name among GenServer's options (`via_start/4`) or as
  the first argument of `:gen_server` and `:gen_statem` (`via_start/5`):
  `gen:start/6` asks for the name in the caller, and starts no process if
  the answer is anything but `:undefined`.
  """
  def via_start(mod, arg, opts, link) do
    {:name, {:via, reg, name}} = :lists.keyfind(:name, 1, opts)

    case via_free(reg, name) do
      :undefined ->
        __MODULE__.via_spawn(mod, arg, opts, link)

      pid ->
        {:error, {:already_started, pid}}
    end
  end

  def via_start(mod, arg, opts, link, {:via, reg, name}) do
    case via_free(reg, name) do
      :undefined -> __MODULE__.via_spawn(mod, arg, opts, link, {:via, reg, name})
      pid -> {:error, {:already_started, pid}}
    end
  end

  # (all three are asked for here, where the caller's code can be named)
  defp via_free(reg, name) do
    __MODULE__.via_known(reg, :"whereis_name/1", :"a start")
    __MODULE__.via_known(reg, :"register_name/2", :"a start")
    __MODULE__.via_known(reg, :"unregister_name/1", :"a start whose init/1 fails")
    reg.whereis_name(name)
  end

  @doc """
  What the new process does before `init/1` (`gen:init_it/7`): it registers
  itself, or finds out who was first. A `gen_statem` (`statem`) then asks for
  its own name and wants to be the answer (`gen:get_proc_name/1`).
  """
  def via_register(reg, name, statem) do
    case reg.register_name(name, self()) do
      :yes -> if statem, do: via_own(reg, name), else: :yes
      :no -> {:taken, reg.whereis_name(name)}
    end
  end

  defp via_own(reg, name) do
    if reg.whereis_name(name) == self(),
      do: :yes,
      else: exit({:process_not_registered_via, reg})
  end

  @doc "`gen:unregister_name/1`, after an `init/1` that gives no server."
  def via_unregister(reg, name), do: reg.unregister_name(name)
end
