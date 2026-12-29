defmodule GlaPlus.Diff.Options do
  @moduledoc false

  alias GlaPlus.{Diff, Scenario, TLC}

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

  def run(target, index, timeout, report) do
    selected =
      case {target, index} do
        {"all", nil} -> @targets
        {t, _} when t in @targets -> [t]
        _ -> raise ArgumentError, "choose one of: all, " <> Enum.join(@targets, ", ")
      end

    for t <- selected, reduce: %{same: 0, different: 0, incomplete: 0} do
      counts ->
        rows = Enum.filter(cases(t), fn {_, i} -> is_nil(index) or i == index end)
        if rows == [], do: raise(ArgumentError, "no case #{index} for #{t}")

        rows
        |> Enum.chunk_every(12)
        |> Enum.reduce(counts, fn group, acc ->
          results = batch(t, group, timeout)

          Enum.zip_reduce(group, results, acc, fn {opts, id}, result, total ->
            report.(t, id, opts, result)
            status = if result == :same, do: :same, else: elem(result, 0)
            Map.update!(total, status, &(&1 + 1))
          end)
        end)
    end
  end

  # An unsupported branch or a bound stops the entire search. Split only
  # that group. Never count an incomplete case as a successful comparison.
  defp batch(target, group, timeout) do
    ids = Enum.map(group, &elem(&1, 1))
    name = "options_#{String.replace(target, ~r/[:.]/, "_")}_#{hd(ids)}_#{List.last(ids)}"

    path =
      Path.join([
        TLC.work_dir(),
        "diff",
        "#{System.pid()}-#{System.unique_integer([:positive])}.ex"
      ])

    File.mkdir_p!(Path.dirname(path))

    result =
      try do
        File.write!(path, source(target, group, ids))
        compare(path, name, ids, timeout)
      after
        File.rm(path)
      end

    case result do
      {:ok, results} ->
        results

      {:unexpected, extra} ->
        throw({:unexpected_cases, target, ids, extra})

      {:incomplete, _} = reason when length(group) == 1 ->
        [reason]

      {:incomplete, _} ->
        {left, right} = Enum.split(group, div(length(group), 2))
        batch(target, left, timeout) ++ batch(target, right, timeout)
    end
  end

  defp compare(path, name, ids, timeout) do
    s =
      Scenario.new(%{
        name: name,
        files: [path],
        clients: [client: {GlaPlus.OptionProbe, :run, []}],
        keep_alive: [:client],
        clock: :quiet,
        bounds: %{max_int: 100_000, max_spawns: 2, max_stack: 30, max_call_timeouts: 1}
      })

    Diff.run_cases(s, ids, timeout)
  end

  defp source(target, group, ids) do
    clauses =
      for {opts, i} <- group do
        """
        def probe(#{i}) do
          #{expression(target, inspect(opts, charlists: :as_lists))}
        catch
          kind, reason -> {kind, reason}
        end
        """
      end

    """
    defmodule GlaPlus.OptionProbe.Server do
      use GenServer
      def init(value), do: {:ok, value}
    end

    defmodule GlaPlus.OptionProbe.Machine do
      @behaviour :gen_statem
      def callback_mode, do: :handle_event_function
      def init(value), do: {:ok, :ready, value}
      def handle_event(_, _, _, _), do: :keep_state_and_data
    end

    defmodule GlaPlus.OptionProbe do
      #{helpers(target)}
      def run do
        id = GlaPlus.Model.choose(#{inspect(ids, charlists: :as_lists)})
        {id, probe(id)}
      end
      #{clauses}
    end
    """
  end

  defp helpers(t) when t in @agent_mfa, do: "def initial(n), do: n + 1"

  # Inspect the link in the child while both processes are alive.
  defp helpers(t) when t in @spawn_mfa do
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

  defp helpers(_), do: ""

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
