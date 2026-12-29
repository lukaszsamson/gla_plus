defmodule GlaPlus.Models.Registry do
  @moduledoc """
  `Registry` as the model has it: this module's code runs wherever a
  scenario's code calls `Registry` (the compiler reads it in place of
  Elixir's own, which is built on ETS tables, partitions and a
  supervisor of its own).

  A registry is two processes and a set of entries `{key, pid, value}`
  kept by the kernel: the supervisor, registered under the registry's
  name, and one partition. Both trap exits. As on the BEAM:
  `register/3` links the caller to the partition and returns its pid; a
  process with keys that ends, with whatever reason, is a message to the
  partition and nothing more; an exit signal to the supervisor from
  anybody but the process that started it is ignored; when the
  supervisor ends (its starter ended, or it was stopped) the partition
  ends with `:shutdown`, and that is what the processes with keys get.
  A key of a `:unique` registry has one process; `lookup/2` and
  `dispatch/3` list the entries in the order they were registered,
  `keys/2` the newest first; an entry is gone some time after its
  process is.

  Modelled: `start_link/1` and `child_spec/1` with `keys: :unique` or
  `:duplicate` and a name, `register/3`, `unregister/2`, `lookup/2`,
  `keys/2`, `count/1`, `update_value/3`, `dispatch/3,4`, `meta/2`,
  `put_meta/3`, and `{:via, Registry, {registry, key}}` names. Not
  modelled: listeners, `select` and `match`.

  There is one partition, whatever `partitions:` says. With more, a
  `:duplicate` registry keeps the entries of a process in the partition
  its pid is hashed to: `lookup/2` lists one partition after the other and
  `dispatch/3` calls the function once for each that has entries. So with
  `partitions:` above 1 these two stop the check as unsupported when the
  entries of the key belong to two or more processes. With those of one
  process they answer, and so does everything else, also in a `:unique`
  registry: the partitions make no difference there. (But for the pid that
  `register/3` returns, the partition's: here it is the same for all.)

  Not meant to be called on the BEAM.
  """
  alias GlaPlus.Prelude, as: K

  # Where a :duplicate registry with several partitions says so: beside
  # what put_meta/3 writes, under a key that is no atom and no tuple, which
  # meta/2 and put_meta/3 do not take. (It is written a step after the
  # registry is there. A lookup in between is not refused, but the run in
  # which it comes after that step is explored too, and stops the check.)
  @partitions 0

  def child_spec(opts) do
    %{
      id: Keyword.get(opts, :name, Registry),
      start: {Registry, :start_link, [opts]},
      type: :supervisor
    }
  end

  def start_link(opts) do
    keys = Keyword.get(opts, :keys)

    keys =
      case keys do
        {:duplicate, partition_strategy} when partition_strategy in [:key, :pid] ->
          K.unsupported(:registry_partition_strategy)

        kind when kind in [:unique, :duplicate] ->
          kind

        _ ->
          raise ArgumentError,
                "expected :keys to be given and be one of :unique, :duplicate, {:duplicate, :key}, or {:duplicate, :pid}, got: #{inspect(keys)}"
      end

    name =
      case Keyword.fetch(opts, :name) do
        {:ok, name} when is_atom(name) ->
          name

        {:ok, other} ->
          raise ArgumentError, "expected :name to be an atom, got: #{inspect(other)}"

        :error ->
          raise ArgumentError, "expected :name option to be present"
      end

    meta = Keyword.get(opts, :meta, [])

    if not Keyword.keyword?(meta) do
      raise ArgumentError, "expected :meta to be a keyword list, got: #{inspect(meta)}"
    end

    partitions = Keyword.get(opts, :partitions, 1)

    if not (is_integer(partitions) and partitions >= 1) do
      raise ArgumentError,
            "expected :partitions to be a positive integer, got: #{inspect(partitions)}"
    end

    # (listeners, compressed: they change what a registry does)
    # (an option that is there twice is the first one)
    if Enum.uniq(Keyword.keys(opts)) -- [:keys, :name, :meta, :partitions] != [],
      do: K.unsupported(:registry_options)

    case Process.whereis(name) do
      nil ->
        parent = self()
        pid = spawn_link(fn -> K.registry_sup(parent) end)

        # two processes can start the same registry at once: the name
        # goes to one of them
        try do
          Process.register(pid, name)
        rescue
          ArgumentError ->
            Process.unlink(pid)
            send(pid, :gla_idle_not_needed)
            {:error, {:already_started, Process.whereis(name)}}
        else
          true ->
            ref = make_ref()
            send(pid, {:gla_go, ref})

            partition =
              receive do
                {^ref, partition} -> partition
              end

            K.rg_new(name, keys, partition)

            if keys == :duplicate and partitions > 1,
              do: K.rg_put_meta(name, @partitions, partitions)

            for {key, value} <- meta, do: K.rg_put_meta(name, key, value)
            {:ok, pid}
        end

      pid ->
        {:error, {:already_started, pid}}
    end
  end

  # A registry that is not there is an ArgumentError with a message of
  # its own. It is made where the operation has failed, so that a
  # registry that is there costs no step more.
  defmacrop known(registry, said \\ nil, do: body) do
    # (said: what a registry with duplicate keys answers; without it the
    # error is passed on as it is)
    other =
      if said,
        do: quote(do: raise(ArgumentError, unquote(said))),
        else: quote(do: reraise(e, __STACKTRACE__))

    quote do
      try do
        unquote(body)
      rescue
        e in ArgumentError -> unquote(other)
      catch
        :error, :gla_unknown_registry ->
          raise ArgumentError, "unknown registry: #{inspect(unquote(registry))}"
      end
    end
  end

  @no_update "Registry.update_value/3 is not supported for {:duplicate, :pid} registries"
  @no_via ":via is not supported for duplicate registries"

  def register(registry, key, value) when is_atom(registry),
    do: known(registry, do: K.rg_register(registry, key, value))

  def unregister(registry, key) when is_atom(registry),
    do: known(registry, do: K.rg_unregister(registry, key))

  def lookup(registry, key) when is_atom(registry),
    do: one_partition(registry, known(registry, do: K.rg_lookup(registry, key)))

  # The entries of a key, if their order does not depend on partitions.
  defp one_partition(registry, entries) do
    if several?(entries) and partitions?(registry), do: K.unsupported(:registry_partitions)
    entries
  end

  defp several?([]), do: false
  defp several?([{pid, _} | rest]), do: others?(rest, pid)

  defp others?([], _pid), do: false
  defp others?([{pid, _} | rest], pid), do: others?(rest, pid)
  defp others?(_, _pid), do: true

  defp partitions?(registry) do
    K.rg_meta(registry, @partitions) != :error
  catch
    # (it has ended since the lookup)
    :error, :gla_unknown_registry -> false
  end

  def keys(registry, pid) when is_atom(registry) and is_pid(pid),
    do: known(registry, do: K.rg_keys(registry, pid))

  def values(registry, key, pid) when is_atom(registry),
    do: only(known(registry, do: K.rg_lookup(registry, key)), pid)

  defp only([], _pid), do: []
  defp only([{pid, value} | rest], pid), do: [value | only(rest, pid)]
  defp only([_ | rest], pid), do: only(rest, pid)
  def count(registry) when is_atom(registry), do: known(registry, do: K.rg_count(registry))

  def update_value(registry, key, fun) when is_atom(registry) and is_function(fun, 1) do
    case known(registry, @no_update, do: K.rg_own(registry, key)) do
      [] ->
        :error

      [old | _] ->
        new = fun.(old)
        K.rg_set(registry, key, new)
        {new, old}
    end
  end

  def meta(registry, key) when is_atom(registry) and (is_atom(key) or is_tuple(key)) do
    K.rg_meta(registry, key)
  catch
    :error, :gla_unknown_registry ->
      raise ArgumentError,
            "unknown registry: #{inspect(registry)}. Either the registry name is invalid or " <>
              "the registry is not running, possibly because its application isn't started"
  end

  def put_meta(registry, key, value) when is_atom(registry) and (is_atom(key) or is_tuple(key)),
    do: known(registry, do: K.rg_put_meta(registry, key, value))

  def dispatch(registry, key, mfa_or_fun, opts \\ [])
      when is_atom(registry) and (is_function(mfa_or_fun, 1) or tuple_size(mfa_or_fun) == 3) do
    # (with parallel: true the callbacks run in other processes)
    if Keyword.get(opts, :parallel, false), do: K.unsupported(:registry_parallel)

    case lookup(registry, key) do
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

  # (of a unique registry; a process that has ended is not there)
  def whereis_name({registry, key}), do: known(registry, @no_via, do: K.rg_whereis(registry, key))
  def whereis_name({registry, key, _value}), do: whereis_name({registry, key})
end
