defmodule GlaPlus.Diff.Options do
  @moduledoc false

  # Compile literals: some BIFs only accept a literal list in the model.
  # Neither the target nor a value interpolated into the program comes
  # from command line text.
  @starts ~w(
    GenServer.start GenServer.start_link :gen_server.start :gen_server.start_link
    :gen_statem.start :gen_statem.start_link Agent.start Agent.start_link
  )
  @named_starts ~w(
    :gen_server.start/4 :gen_server.start_link/4 :gen_statem.start/4 :gen_statem.start_link/4
  )
  @agent_mfa ~w(Agent.start/4 Agent.start_link/4)
  @spawn_mfa ~w(:erlang.spawn_opt/4 Process.spawn/4)
  @others ~w(
    :ets.new :ets.setopts :counters.new :atomics.new
    :erlang.send_after :erlang.start_timer :erlang.cancel_timer :erlang.demonitor
    :erlang.send :erlang.monitor :erlang.spawn_opt :erlang.unique_integer :erlang.alias
    Process.send_after Process.cancel_timer Process.demonitor Process.send
    Process.monitor Process.spawn Process.alias String.split :binary.split
  )
  @targets @starts ++ @others ++ @named_starts ++ @agent_mfa ++ @spawn_mfa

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

  defp pairs(t) when t in @named_starts or t in @agent_mfa do
    [
      {{:name, :first}, {:name, :second}},
      {{:spawn_opt, []}, {:spawn_opt, [bogus: 1]}}
    ]
  end

  defp pairs(t) when t in @spawn_mfa,
    do: [{:monitor, :link}, {{:monitor, [tag: :job]}, :link}]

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

  def helpers(t) when t in @agent_mfa, do: "def initial(n), do: n + 1"

  # Inspect the link in the child while both processes are alive.
  def helpers(t) when t in @spawn_mfa do
    """
    def report_link(parent) do
      {:links, links} = Process.info(self(), :links)
      send(parent, {:linked, self(), parent in links})
    end

    defp linked(pid) do
      receive do
        {:linked, ^pid, flag} -> flag
      after
        1000 -> :missing_reply
      end
    end
    """
  end

  def helpers(_), do: ""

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

  # For the four-argument OTP starts the explicit local name has to win
  # even if the option list suggests a different name.
  defp expression(t, o) when t in @named_starts do
    target = String.trim_trailing(t, "/4")
    callback = if String.starts_with?(t, ":gen_statem."), do: "Machine", else: "Server"

    """
    case #{target}({:local, :fixed}, GlaPlus.OptionProbe.#{callback}, 1, #{o}) do
      {:ok, pid} when is_pid(pid) ->
        {:links, links} = Process.info(self(), :links)
        {:started, Process.whereis(:fixed) == pid, pid in links}
      other -> other
    end
    """
  end

  defp expression(t, o) when t in @agent_mfa do
    target = String.trim_trailing(t, "/4")

    """
    case #{target}(__MODULE__, :initial, [41], #{o}) do
      {:ok, pid} when is_pid(pid) ->
        {:links, links} = Process.info(self(), :links)
        {:started, Agent.get(pid, & &1, 5000), pid in links,
         Process.whereis(:first) == pid, Process.whereis(:second) == pid}
      other -> other
    end
    """
  end

  defp expression(t, o) when t in @spawn_mfa do
    target = String.trim_trailing(t, "/4")

    """
    case #{target}(__MODULE__, :report_link, [self()], #{o}) do
      pid when is_pid(pid) -> {:spawned, linked(pid)}
      {pid, ref} when is_pid(pid) and is_reference(ref) ->
        link = linked(pid)
        receive do
          {tag, ^ref, :process, ^pid, reason} -> {:monitored, link, tag, reason}
        after
          1000 -> :missing_notification
        end
      other -> {:unexpected, other}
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
