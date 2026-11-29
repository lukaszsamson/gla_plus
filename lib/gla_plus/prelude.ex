defmodule GlaPlus.Prelude do
  @moduledoc """
  Library functions as the model runs them: plain Elixir, translated like
  the scenario's own code, in place of an OTP function whose own source
  goes through machinery the model has no use for.

  Not meant to be called on the BEAM.
  """

  @doc """
  `GenServer.stop/3`. On the BEAM `proc_lib:stop/3` starts a helper
  process that monitors the server, sends it the system message
  `{terminate, Reason}`, takes the answer and waits for the server to be
  gone. Here the caller does that itself. The request is a mailbox entry
  of its own kind, which the kernel takes in its turn: it answers
  `{ref, :ok}`, runs `terminate/2` and ends the server with `reason`.

  As on the BEAM the result is `:ok` only when the server answered and
  then ended with `reason`. A server that was gone already, or that
  ended before it took the request, is an exit, whatever its reason. A
  finite timeout stops the check as unsupported.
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
  same without the wrapping of the exit reason, and without the check for
  the caller stopping itself (which waits for ever, there as here).
  """
  def gen_stop(server, reason, timeout) do
    case GenServer.whereis(server) do
      nil -> exit(:noproc)
      pid -> proc_stop(pid, reason, timeout)
    end
  end

  # proc_lib:stop/3
  defp proc_stop(pid, reason, timeout) do
    if timeout != :infinity, do: GlaPlus.Prelude.stop_timeout()
    ref = Process.monitor(pid)
    GlaPlus.Prelude.stop_request(pid, reason, ref)

    receive do
      {^ref, :ok} ->
        receive do
          {:DOWN, ^ref, _, _, ^reason} -> :ok
          {:DOWN, ^ref, _, _, other} -> exit(other)
        end

      {:DOWN, ^ref, _, _, :noproc} ->
        exit(:noproc)

      {:DOWN, ^ref, _, _, other} ->
        exit({other, {:sys, :terminate, [pid, reason, timeout]}})
    end
  end

  @doc """
  `:sys.terminate/2,3`: the request, and its answer. It does not wait for
  the process to be gone. A timeout is not modelled (the call waits).
  """
  def sys_terminate(name, reason, timeout) do
    mfa = {:sys, :terminate, [name, reason, timeout]}

    case GenServer.whereis(name) do
      nil ->
        exit({:noproc, mfa})

      pid ->
        ref = Process.monitor(pid)
        GlaPlus.Prelude.stop_request(pid, reason, ref)

        receive do
          {^ref, :ok} ->
            Process.demonitor(ref, [:flush])
            :ok

          {:DOWN, ^ref, _, _, other} ->
            exit({other, mfa})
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
        pg_new: 2,
        pg_join: 3,
        pg_leave: 3,
        pg_members: 2,
        pg_groups: 1,
        gl_set: 2,
        gl_del: 1
      ] do
    args = Macro.generate_arguments(arity, __MODULE__)
    def unquote(name)(unquote_splicing(args)), do: :erlang.nif_error({:model_only, unquote(args)})
  end

  @doc false
  # (kernel operations: the compiler answers these calls itself)
  def stop_request(_pid, _reason, _ref), do: :erlang.nif_error(:model_only)
  @doc false
  def stop_timeout, do: :erlang.nif_error(:model_only)

  @doc """
  `spawn_opt/2` with the options the model has.
  """
  def spawn_opt(fun, []), do: spawn(fun)
  def spawn_opt(fun, [:link]), do: spawn_link(fun)
  def spawn_opt(fun, [:monitor]), do: spawn_monitor(fun)
  def spawn_opt(fun, [:link, :monitor]), do: __MODULE__.spawn_link_monitor(fun)
  def spawn_opt(fun, [:monitor, :link]), do: __MODULE__.spawn_link_monitor(fun)
  def spawn_opt(_fun, _opts), do: unsupported(:spawn_opt)

  @doc false
  def spawn_link_monitor(_fun), do: :erlang.nif_error(:model_only)

  @doc """
  `Task.async_stream/3,5`: see `GlaPlus.Models.TaskStream`.
  """
  def task_async_stream(enum, fun, opts),
    do: GlaPlus.Models.TaskStream.new(enum, fun, opts, :link)

  def task_async_stream_mfa(enum, mod, fun, args, opts),
    do: GlaPlus.Models.TaskStream.new(enum, fn x -> apply(mod, fun, [x | args]) end, opts, :link)

  @doc """
  `Task.Supervisor.async_stream/4,6` and `async_stream_nolink/4,6`.
  """
  def task_sup_stream(sup, enum, fun, opts, link) do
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
end
