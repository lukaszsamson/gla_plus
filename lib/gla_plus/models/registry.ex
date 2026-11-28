defmodule GlaPlus.Models.Registry do
  @moduledoc """
  `Registry` as the model has it: this module's code runs wherever a
  scenario's code calls `Registry` (the compiler reads it in place of
  Elixir's own, which is built on ETS tables, partitions and a
  supervisor of its own).

  A registry is a process that does nothing, registered under the
  registry's name, and a set of entries `{key, pid, value}` kept by the
  kernel. As on the BEAM: `register/3` links the caller to the registry,
  a key of a `:unique` registry has one process, and an entry is gone
  when its process is.

  Modelled: `start_link/1` and `child_spec/1` with `keys: :unique` or
  `:duplicate` and a name, `register/3`, `unregister/2`, `lookup/2`,
  `keys/2`, `count/1`, `update_value/3`, `dispatch/3,4`, `meta/2`,
  `put_meta/3`, and `{:via, Registry, {registry, key}}` names. Not
  modelled: partitions (there is one, whatever `partitions:` says),
  listeners, `select` and `match`.

  Not meant to be called on the BEAM.
  """
  alias GlaPlus.Prelude, as: K

  def child_spec(opts) do
    %{
      id: Keyword.get(opts, :name, Registry),
      start: {Registry, :start_link, [opts]},
      type: :supervisor
    }
  end

  def start_link(opts) do
    name = Keyword.fetch!(opts, :name)
    keys = Keyword.fetch!(opts, :keys)

    # (listeners, compressed: they change what a registry does)
    if Keyword.keys(opts) -- [:keys, :name, :meta, :partitions] != [],
      do: K.unsupported(:registry_options)

    case Process.whereis(name) do
      nil ->
        pid = spawn_link(fn -> K.idle() end)

        # two processes can start the same registry at once: the name
        # goes to one of them
        try do
          Process.register(pid, name)
        rescue
          ArgumentError ->
            send(pid, :gla_idle_not_needed)
            {:error, {:already_started, Process.whereis(name)}}
        else
          true ->
            K.rg_new(name, keys, pid)
            for {key, value} <- Keyword.get(opts, :meta, []), do: K.rg_put_meta(name, key, value)
            {:ok, pid}
        end

      pid ->
        {:error, {:already_started, pid}}
    end
  end

  def register(registry, key, value), do: K.rg_register(registry, key, value)
  def unregister(registry, key), do: K.rg_unregister(registry, key)
  def lookup(registry, key), do: K.rg_lookup(registry, key)
  def keys(registry, pid), do: K.rg_keys(registry, pid)
  def count(registry), do: K.rg_count(registry)

  def update_value(registry, key, fun) do
    case K.rg_own(registry, key) do
      [] ->
        :error

      [old | _] ->
        new = fun.(old)
        K.rg_set(registry, key, new)
        {new, old}
    end
  end

  def meta(registry, key), do: K.rg_meta(registry, key)
  def put_meta(registry, key, value), do: K.rg_put_meta(registry, key, value)

  def dispatch(registry, key, mfa_or_fun, opts \\ []) do
    # (with parallel: true the callbacks run in other processes)
    if Keyword.get(opts, :parallel, false), do: K.unsupported(:registry_parallel)

    case K.rg_lookup(registry, key) do
      [] ->
        :ok

      entries ->
        case mfa_or_fun do
          {mod, fun, args} -> apply(mod, fun, [entries | args])
          fun when is_function(fun, 1) -> fun.(entries)
        end
    end

    :ok
  end

  def whereis_name({registry, key}) do
    case K.rg_lookup(registry, key) do
      [{pid, _} | _] -> pid
      [] -> :undefined
    end
  end
end
