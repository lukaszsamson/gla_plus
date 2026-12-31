defmodule GlaPlus.RealRuns do
  @moduledoc """
  Runs on real nodes, or on the BEAM of the tests, compared with the
  model, without a claim about how fast the machine is.

    * `two/5`, `three/4`: `TwoNodes.run/5` and `ThreeNodes.run/4`, made
      again when `:peer` gave up on a node of the run.
    * `among/2,3`: every run is one of the model's outcomes.
    * `shows/4`: the same, and one outcome is seen in a bounded number of
      runs. For a test that shows that real nodes can do something.
    * `counted/3`: makes a run again if it did not get to what the test is
      about. The fixture says so itself, with `{:missed, why}` as a
      result: a run is never left out for the outcome it had.
    * `alone/1`: a case on this BEAM, over when the names it registered
      (processes and tables) are free again.
    * `on_time/3`: a case on this BEAM whose timers have one order. A run
      that had them in another order is made again if a moment of that
      very run came late.

  Whatever is made again is printed.
  """
  import ExUnit.Assertions, only: [flunk: 1]

  alias GlaPlus.{NodeRestarts, ThreeNodes, TwoNodes}

  @tries 20
  @boots 10
  @timed 3
  # (whose times `traced/1` knows)
  @calls [
    {:erlang, :start_timer, 3},
    {:erlang, :start_timer, 4},
    {:erlang, :send_after, 3},
    {:erlang, :send_after, 4},
    {Process, :sleep, 1}
  ]

  @doc "`GlaPlus.TwoNodes.run/5` on nodes that are ready in time."
  def two(dir, mod, left, right, opts \\ []),
    do: booted(fn -> TwoNodes.run(dir, mod, left, right, opts) end, @boots)

  @doc "`GlaPlus.ThreeNodes.run/4` on nodes that are ready in time."
  def three(dir, mod, funs, opts \\ []),
    do: booted(fn -> ThreeNodes.run(dir, mod, funs, opts) end, @boots)

  # `:peer` gives a node 15 seconds to boot and a call of the harness 5
  # seconds, which is not enough on a very busy machine. One that has no
  # local ports left cannot start a node or connect two. It is the harness
  # that exits or raises then: what a function does is a result and is
  # returned, and a run that does not finish is none of these. Before the
  # functions run no outcome can be hidden by another try. Once they run, a
  # call that is not answered can be their doing (a program that blocks its
  # node): that is excused once.
  defp booted(run, tries, excused \\ 0) do
    run.()
  catch
    kind, reason when tries > 1 ->
      stack = __STACKTRACE__
      started = started?(reason, stack)

      if gave_up?(kind, reason, stack) and not (started and excused > 0) do
        note("""
        a run on real nodes is made again (#{tries - 1} tries left): the harness gave up \
        #{if started, do: "while the functions ran", else: "before the functions ran"}: \
        #{inspect({kind, reason}, limit: 20)}
        """)

        Process.sleep(2_000)
        booted(run, tries - 1, if(started, do: excused + 1, else: excused))
      else
        :erlang.raise(kind, reason, stack)
      end
  end

  defp gave_up?(:exit, :timeout, stack), do: in_stack?(stack, :peer, [:start_it])
  defp gave_up?(:exit, {:boot_failed, _}, stack), do: in_stack?(stack, :peer, [:start_it])

  defp gave_up?(:exit, {:timeout, {:gen_server, :call, [_, {:call, _, _, _} | _]}}, stack),
    do: in_stack?(stack, :peer, [:call])

  # (`true = :peer.call(peer, Node, :connect, [node])`)
  defp gave_up?(:error, {:badmatch, false}, [{mod, _, _, _} | _]),
    do: mod in [TwoNodes, ThreeNodes]

  defp gave_up?(_, _, _), do: false

  # The harness sends each function its `:go`, and then looks at them in
  # the loop of GlaPlus.NodeRestarts (which starts nodes again, too).
  @looks [:loop, :serve, :read, :result, :where, :stop, :start]
  defp started?({:timeout, {_, _, [_, {:call, :erlang, :send, _} | _]}}, _), do: true
  defp started?(_, stack), do: in_stack?(stack, NodeRestarts, @looks)

  defp in_stack?(stack, mod, funs),
    do: Enum.any?(stack, fn {m, f, _, _} -> m == mod and f in funs end)

  @doc "Says something about a run that passes: ExUnit prints only failures."
  def note(text), do: IO.puts(:stderr, ["\nreal runs: ", String.trim(text)])

  @doc """
  Every one of `seen`, one run at least, is one of `outcomes`, the model's.
  Include the scenario and known scheduling choices in `context` when
  several cases share one test. Trial indices are positions in `seen`:
  concurrent trials can finish out of order.
  """
  def among([_ | _] = seen, outcomes, context \\ []) do
    case Enum.uniq(seen) -- outcomes do
      [] ->
        :ok

      outside ->
        trials =
          for {result, n} <- Enum.with_index(seen, 1), result in outside do
            "trial #{n}: #{full(result)}"
          end

        flunk("""
        the real runs gave what the model has not (Elixir #{System.version()}, OTP #{otp_version()}):
          #{Enum.join(trials, "\n  ")}
        run context: #{if context == [], do: "see the failing test", else: full(context)}
        Trial numbers follow the input list. Process interleaving was not recorded.
        all #{length(seen)} runs, with their counts:
          #{full(Enum.frequencies(seen))}
        the model has:
          #{lines(outcomes)}
        """)
    end
  end

  defp otp_version do
    release = System.otp_release()
    path = Path.join([to_string(:code.root_dir()), "releases", release, "OTP_VERSION"])

    case File.read(path) do
      {:ok, version} -> String.trim(version)
      _ -> release
    end
  end

  defp full(term), do: inspect(term, limit: :infinity, printable_limit: :infinity)

  @doc """
  Calls `run` until it gives `wanted`, at most `tries` times. Each result
  before it has to be allowed: one of a list, or one for which a function
  is true. Returns all the results. A `run` with one argument is given the
  number of the try, from 1 on: a delay that is to be long enough can grow.
  """
  def shows(run, wanted, allowed, tries \\ @tries) do
    seen =
      Enum.reduce_while(1..tries, [], fn n, seen ->
        result = if is_function(run, 1), do: run.(n), else: run.()

        cond do
          result == wanted ->
            {:halt, [result | seen]}

          allowed?(allowed, result) ->
            {:cont, [result | seen]}

          true ->
            flunk("""
            a real run gave what is not allowed:
              #{inspect(result, limit: :infinity)}
            the runs before it: #{inspect(Enum.frequencies(seen), limit: :infinity)}
            #{if is_list(allowed), do: "allowed:\n  " <> lines(allowed)}
            """)
        end
      end)

    if wanted not in seen do
      flunk("""
      not seen in #{tries} real runs:
        #{inspect(wanted, limit: :infinity)}
      they gave: #{inspect(Enum.frequencies(seen), limit: :infinity)}
      """)
    end

    seen
  end

  defp allowed?(list, result) when is_list(list), do: result in list
  defp allowed?(fun, result) when is_function(fun, 1), do: fun.(result)

  @doc """
  The first run in which no process has `{:ok, {:missed, why}}` as its
  result. `what` is said when `tries` runs have all missed it.
  """
  def counted(run, what, tries \\ @tries) do
    Enum.reduce_while(1..tries, [], fn _, missed ->
      result = run.()
      if missed?(result), do: {:cont, [result | missed]}, else: {:halt, {:counted, result}}
    end)
    |> case do
      {:counted, result} -> result
      missed -> flunk("no run in #{tries} got to #{what}: #{inspect(Enum.frequencies(missed))}")
    end
  end

  defp missed?(result) when is_tuple(result),
    do: Enum.any?(Tuple.to_list(result), &match?({:ok, {:missed, _}}, &1))

  # The processes of a case are linked to the one that runs it: they end a
  # moment after it, and the next case could find their names taken. A name
  # that stays is a failure, whoever registered it: a fixture that leaves a
  # process behind, or a service of this VM that the case was the first to
  # start (none is known).
  @doc """
  Calls `run` and waits until every name of a process and of a table that
  was not there before is gone.
  """
  def alone(run) do
    before = names()
    result = run.()
    left = gone(before, System.monotonic_time(:millisecond) + 30_000)
    if left != [], do: flunk("the case left these names behind: #{inspect(left)}")
    result
  end

  defp gone(before, until) do
    left = names() -- before

    if left == [] or System.monotonic_time(:millisecond) > until do
      left
    else
      Process.sleep(1)
      gone(before, until)
    end
  end

  defp names,
    do: Process.registered() ++ for(t <- :ets.all(), is_atom(t), do: {:table, t})

  @doc """
  `run` gives `expected`: for a program, in processes that `run` starts,
  that has timers in one order `2 * margin` ms or more apart. A run that
  has the same in another order is made again, twice at most, if a moment
  of that run came `margin` ms or more after it was due. Anything else
  fails at once.

  The moments are those of the processes that `run` starts, which are
  traced: a timer's message and the end of a `Process.sleep/1` after
  their time; a message that was sent; what a process does after the last
  message or sleep it had (it starts a timer; the first process sends).
  """
  def on_time(expected, margin, run, tries \\ @timed) do
    {result, moments} = traced(run)
    late = for {what, ms} <- moments, ms >= margin, do: "#{ms} ms: #{what}"

    if result == expected do
      result
    else
      text = """
      the BEAM gave
        #{inspect(result, limit: :infinity)}
      and not
        #{inspect(expected, limit: :infinity)}
      moments that came #{margin} ms or more after they were due:
        #{if late == [], do: "none", else: Enum.join(late, "\n  ")}
      """

      if tries > 1 and late != [] and reordered?(result, expected) do
        note("a run is made again (#{tries - 1} tries left): " <> text)
        on_time(expected, margin, run, tries - 1)
      else
        flunk(text)
      end
    end
  end

  @doc "The same elements, in another order in some list or tuple of it."
  def reordered?(a, b) when is_tuple(a) and is_tuple(b),
    do: reordered?(Tuple.to_list(a), Tuple.to_list(b))

  def reordered?(a, b) when is_list(a) and is_list(b) and length(a) == length(b) do
    Enum.sort(a) == Enum.sort(b) or
      Enum.all?(Enum.zip(a, b), fn {x, y} -> x == y or reordered?(x, y) end)
  end

  def reordered?(_, _), do: false

  @doc "What `run` gives, and `{what, ms late}` for each moment (see `on_time/3`)."
  def traced(run) do
    me = self()
    tracer = spawn_link(fn -> collect([]) end)
    returns = [{:_, [], [{:return_trace}]}]
    for call <- @calls, do: :erlang.trace_pattern(call, returns, [:global])
    flags = [:call, :send, :receive, :procs, :set_on_spawn, :monotonic_timestamp]
    :erlang.trace(me, true, [{:tracer, tracer} | flags])

    result =
      try do
        run.()
      after
        :erlang.trace(me, false, [:all])
        for call <- @calls, do: :erlang.trace_pattern(call, false, [:global])
      end

    delivered = :erlang.trace_delivered(:all)
    receive do: ({:trace_delivered, :all, ^delivered} -> :ok)
    send(tracer, {:events, me})
    events = receive(do: ({:events, ^tracer, events} -> events))
    {result, moments(events, me)}
  end

  defp collect(events) do
    receive do
      {:events, to} -> send(to, {:events, self(), Enum.reverse(events)})
      event when elem(event, 0) == :trace_ts -> collect([event | events])
    end
  end

  # `last`: when a process last got something or did something; `due`: when a
  # message is to come; `calls`: the traced calls a process is in.
  defp moments(events, me) do
    start = %{last: %{}, due: %{}, calls: %{}, first: [], late: []}
    # (the events of one process are in order, those of two need not be)
    events = Enum.sort_by(events, &elem(&1, tuple_size(&1) - 1))
    Enum.reverse(Enum.reduce(events, start, &moment(&1, &2, me)).late)
  end

  defp moment({:trace_ts, me, :spawn, pid, _, _}, s, me), do: %{s | first: [pid | s.first]}
  defp moment({:trace_ts, me, :send, message, _to, at}, s, me), do: due(s, message, at, 0)
  defp moment(event, s, me) when elem(event, 1) == me, do: s

  defp moment({:trace_ts, pid, :spawned, _, _, at}, s, _), do: did(s, pid, at)

  defp moment({:trace_ts, pid, :call, {_, fun, args}, at}, s, _) do
    s = if fun == :sleep, do: s, else: waited(s, pid, "#{fun} is called", at)
    %{s | calls: Map.update(s.calls, pid, [{args, at}], &[{args, at} | &1])}
  end

  defp moment({:trace_ts, pid, :return_from, {_, fun, _}, value, at}, s, _) do
    [{[first | rest], from} | calls] = s.calls[pid]
    s = did(%{s | calls: Map.put(s.calls, pid, calls)}, pid, at)

    case {fun, rest} do
      {:sleep, _} when is_integer(first) -> late(s, "the end of a sleep", from, first, at)
      {:sleep, _} -> s
      {:start_timer, [_, _]} -> due(s, {:timer, value}, from, first)
      {:start_timer, [_, _, []]} -> due(s, {:timer, value}, from, first)
      {:send_after, [_, message]} -> due(s, message, from, first)
      {:send_after, [_, message, []]} -> due(s, message, from, first)
      # (a time of the clock, not of a timer)
      _ -> s
    end
  end

  defp moment({:trace_ts, pid, :send, message, _to, at}, s, _) do
    s = if pid in s.first, do: waited(s, pid, "a message is sent", at), else: s
    due(s, message, at, 0)
  end

  defp moment({:trace_ts, pid, :receive, message, at}, s, _) do
    s = did(s, pid, at)

    key =
      case message do
        {:timeout, ref, _} when is_reference(ref) -> {:timer, ref}
        _ -> message
      end

    case s.due do
      %{^key => [{from, ms} | more]} ->
        late(
          %{s | due: Map.put(s.due, key, more)},
          "the message #{inspect(message)}",
          from,
          ms,
          at
        )

      _ ->
        s
    end
  end

  defp moment(_, s, _), do: s

  defp did(s, pid, at), do: %{s | last: Map.put(s.last, pid, at)}

  defp waited(s, pid, what, at),
    do: did(late(s, what, Map.get(s.last, pid, at), 0, at), pid, at)

  defp due(s, key, from, ms),
    do: %{s | due: Map.update(s.due, key, [{from, ms}], &(&1 ++ [{from, ms}]))}

  defp late(s, what, from, ms, at) do
    late = System.convert_time_unit(at - from, :nanosecond, :millisecond) - ms
    %{s | late: [{what, late} | s.late]}
  end

  defp lines(terms), do: Enum.map_join(terms, "\n  ", &full/1)
end
