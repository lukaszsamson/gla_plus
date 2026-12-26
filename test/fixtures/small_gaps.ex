defmodule Fix.SmallGaps do
  @moduledoc false

  # ---- maps:from_keys/2

  # (improper: a list with a tail that is no list)
  def keys(improper) do
    keys = [:a, {:x, 1}, :a, "b", 1]
    map = Map.from_keys(keys, [])

    [
      map,
      :maps.from_keys([], 0),
      Map.from_keys([:a, :a], :last),
      # equal to the same map built another way, and used as one
      map == :maps.from_list(for key <- keys, do: {key, []}),
      Map.from_keys([], 0) == %{},
      map_size(map),
      Map.put(map, :a, 1),
      bad_keys(:x),
      bad_keys(%{a: 1}),
      bad_keys([:a | improper])
    ]
  end

  defp bad_keys(keys) do
    :maps.from_keys(keys, 0)
  rescue
    ArgumentError -> :badarg
  end

  # ---- a function that takes an argument, handed to a spawn, which calls
  # it with none

  # (from the process dictionary, so that Elixir's types do not know it)
  defp one, do: Process.get(:not_there, fn _ -> :ok end)

  # {the call, what the caller gets, what the monitor reports, what the link
  # reports}, one after the other in one process.
  def plain do
    [
      {:spawn, watch(false, fn -> :erlang.spawn(one()) end)},
      {:spawn_link, watch(true, fn -> :erlang.spawn_link(one()) end)},
      {:spawn_monitor, watch(false, fn -> :erlang.spawn_monitor(one()) end)}
    ]
  end

  # The options written out in the call.
  def written do
    [
      watch(false, fn -> :erlang.spawn_opt(one(), []) end),
      watch(true, fn -> :erlang.spawn_opt(one(), [:link]) end),
      watch(false, fn -> :erlang.spawn_opt(one(), [:monitor]) end),
      watch(false, fn -> :erlang.spawn_opt(one(), monitor: []) end),
      watch(false, fn -> :erlang.spawn_opt(one(), monitor: [tag: :t]) end),
      watch(true, fn -> :erlang.spawn_opt(one(), [:link, monitor: []]) end),
      watch(true, fn -> :erlang.spawn_opt(one(), [:link, monitor: [tag: :t]]) end),
      watch(true, fn -> Process.spawn(one(), [:link]) end),
      watch(false, fn -> Process.spawn(one(), [:monitor]) end)
    ]
  end

  # The options as a value.
  def value(opts), do: watch(:link in opts, fn -> :erlang.spawn_opt(one(), opts) end)

  # (what is no function at all is badarg everywhere)
  def no_function(opts) do
    :erlang.spawn_opt(Process.get(:not_there, :none), opts)
  rescue
    ArgumentError -> :badarg
  end

  defp watch(linked?, start) do
    Process.flag(:trap_exit, true)

    try do
      start.()
    rescue
      ArgumentError -> :badarg
    else
      {pid, ref} -> {:pid_and_ref, down(pid, ref), linked(pid, linked?)}
      pid -> {:pid, :no_monitor, linked(pid, linked?)}
    end
  end

  defp down(pid, ref) do
    receive do
      {tag, ^ref, :process, ^pid, reason} -> {tag, short(reason)}
    end
  end

  defp linked(pid, true) do
    receive do
      {:EXIT, ^pid, reason} -> short(reason)
    end
  end

  defp linked(pid, false) do
    receive do
      {:EXIT, ^pid, _} -> :exit_without_a_link
    after
      0 -> :no_link
    end
  end

  defp short({{:badarity, {fun, []}}, stack}) when is_function(fun, 1) and is_list(stack),
    do: :badarity

  defp short(other), do: other

  # ---- the list of options as a value

  def options(opts) do
    :erlang.spawn_opt(fn -> :ok end, opts)
    :ok
  end
end
