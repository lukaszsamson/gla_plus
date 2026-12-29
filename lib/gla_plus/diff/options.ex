defmodule GlaPlus.Diff.Options do
  @moduledoc false

  # Compile literals: some BIFs only accept a literal list in the model.
  # Neither the target nor a value interpolated into the program comes
  # from command line text.
  @starts ~w(
    GenServer.start GenServer.start_link :gen_server.start :gen_server.start_link
    :gen_statem.start :gen_statem.start_link Agent.start Agent.start_link
  )
  @others ~w(
    :ets.new :ets.setopts :counters.new :atomics.new
    :erlang.send_after :erlang.start_timer :erlang.cancel_timer :erlang.demonitor
    :erlang.send :erlang.monitor :erlang.spawn_opt :erlang.unique_integer :erlang.alias
    Process.send_after Process.cancel_timer Process.demonitor Process.send
    Process.monitor Process.spawn Process.alias String.split :binary.split
  )
  @targets @starts ++ @others

  def targets, do: @targets

  # Include defaults, invalid elements and both orders of each pair.
  def cases(target) when target in @targets do
    pairs = pairs(target)
    singles = for {x, y} <- pairs, v <- [x, y], do: [v]
    repeated = for {x, y} <- pairs, v <- [[x, x], [x, y], [y, x]], do: v

    ([[]] ++ singles ++ repeated ++ [[:invalid], [invalid: true], [1]])
    |> Enum.uniq()
    |> Enum.with_index(1)
  end

  defp pairs(target) when target in @starts do
    [
      {{:name, :first}, {:name, :second}},
      {{:spawn_opt, []}, {:spawn_opt, [priority: :invalid]}},
      {{:spawn_opt, [priority: :low]}, {:spawn_opt, [bogus: 1]}},
      {{:timeout, :infinity}, {:timeout, -1}}
    ]
  end

  defp pairs(":ets.new"),
    do: [
      {:bag, :set},
      {:private, :public},
      {{:keypos, 2}, {:keypos, 0}},
      {{:read_concurrency, true}, {:read_concurrency, 1}}
    ]

  defp pairs(":ets.setopts"), do: [{{:protection, :private}, {:protection, :public}}]
  defp pairs(":counters.new"), do: [{:atomics, :write_concurrency}]
  defp pairs(":atomics.new"), do: [{{:signed, true}, {:signed, false}}]

  defp pairs(t) when t in [":erlang.cancel_timer", "Process.cancel_timer"],
    do: [{{:info, true}, {:info, false}}, {{:async, true}, {:async, false}}]

  defp pairs(t) when t in [":erlang.demonitor", "Process.demonitor"], do: [{:flush, :info}]
  defp pairs(t) when t in [":erlang.send", "Process.send"], do: [{:nosuspend, :noconnect}]
  defp pairs(t) when t in [":erlang.monitor", "Process.monitor"], do: [{{:tag, :a}, {:tag, :b}}]

  defp pairs(t) when t in [":erlang.spawn_opt", "Process.spawn"],
    do: [{{:priority, :normal}, {:priority, :bad}}, {:monitor, :link}]

  defp pairs(t) when t in [":erlang.alias", "Process.alias"], do: [{:explicit_unalias, :reply}]
  defp pairs(":binary.split"), do: [{:global, :trim}, {:trim, :trim_all}]
  defp pairs("String.split"), do: [{{:trim, true}, {:trim, false}}, {{:parts, 2}, {:parts, 0}}]
  defp pairs(":erlang.unique_integer"), do: [{:monotonic, :positive}]

  defp pairs(t) when t in [":erlang.send_after", ":erlang.start_timer", "Process.send_after"],
    do: [{{:abs, false}, {:abs, 1}}]

  def probes(target) do
    for {opts, _} <- cases(target),
        do: {opts, expression(target, inspect(opts, charlists: :as_lists))}
  end

  defp expression(t, o) when t in @starts do
    args =
      cond do
        String.starts_with?(t, ":gen_statem.") -> "GlaPlus.OptionProbe.Machine, 1"
        String.starts_with?(t, "Agent.") -> "fn -> 1 end"
        true -> "GlaPlus.OptionProbe.Server, 1"
      end

    """
    case #{t}(#{args}, #{o}) do
      {:ok, pid} -> {:started, Process.whereis(:first) == pid, Process.whereis(:second) == pid}
      other -> other
    end
    """
  end

  defp expression(":ets.new", o),
    do: """
    t = :ets.new(:example, #{o})
    {:ets.info(t, :type), :ets.info(t, :protection), :ets.info(t, :keypos)}
    """

  defp expression(":ets.setopts", o),
    do: """
    t = :ets.new(:example, [])
    {:ets.setopts(t, #{o}), :ets.info(t, :protection)}
    """

  defp expression(":counters.new", o), do: ":counters.get(:counters.new(1, #{o}), 1)"
  defp expression(":atomics.new", o), do: ":atomics.get(:atomics.new(1, #{o}), 1)"

  defp expression(t, o) when t in [":erlang.send_after", ":erlang.start_timer"],
    do: "is_reference(#{t}(0, self(), :later, #{o}))"

  defp expression("Process.send_after", o),
    do: "is_reference(Process.send_after(self(), :later, 0, #{o}))"

  defp expression(t, o) when t in [":erlang.cancel_timer", "Process.cancel_timer"],
    do: """
    ref = :erlang.send_after(60_000, self(), :later)
    case #{t}(ref, #{o}) do
      n when is_integer(n) -> :remaining
      other -> other
    end
    """

  defp expression(t, o) when t in [":erlang.demonitor", "Process.demonitor"],
    do: "#{t}(Process.monitor(self()), #{o})"

  defp expression(t, o) when t in [":erlang.send", "Process.send"],
    do: "#{t}(self(), :hello, #{o})"

  defp expression(":erlang.monitor", o),
    do: "is_reference(:erlang.monitor(:process, self(), #{o}))"

  defp expression(t, o) when t in [":erlang.spawn_opt", "Process.spawn"],
    do: """
    case #{t}(fn -> :ok end, #{o}) do
      pid when is_pid(pid) -> :spawned
      {pid, ref} when is_pid(pid) and is_reference(ref) -> :monitored
      other -> {:unexpected, other}
    end
    """

  defp expression("Process.monitor", o), do: "is_reference(Process.monitor(self(), #{o}))"

  defp expression(t, o) when t in [":erlang.alias", "Process.alias"],
    do: "is_reference(#{t}(#{o}))"

  defp expression(t, o) when t in ["String.split", ":binary.split"],
    do: ~s|#{t}("a,,b,", ",", #{o})|

  defp expression(":erlang.unique_integer", o), do: "is_integer(:erlang.unique_integer(#{o}))"
end
