defmodule GlaPlus.RealRuns do
  @moduledoc """
  Runs on real nodes, or on the BEAM of the tests, compared with the
  model, without a claim about how fast the machine is.

    * `two/5`, `three/4`: `TwoNodes.run/5` and `ThreeNodes.run/4`, made
      again when `:peer` gave up on a node of the run.
    * `among/2`: every run is one of the model's outcomes.
    * `shows/4`: the same, and one outcome is seen in a bounded number of
      runs. For a test that shows that real nodes can do something.
    * `counted/3`: makes a run again if it did not get to what the test is
      about. The fixture says so itself, with `{:missed, why}` as a
      result: a run is never left out for the outcome it had.
    * `alone/1`: a case on this BEAM, over when the names it registered
      (processes and tables) are free again.
    * `on_time/3`: a case on this BEAM with timers that the model compares
      exactly. A run in which this VM stood still for longer than the
      margin between two of them is made again.
  """
  import ExUnit.Assertions, only: [flunk: 1]

  alias GlaPlus.{ThreeNodes, TwoNodes}

  @tries 20
  @boots 10

  @doc "`GlaPlus.TwoNodes.run/5` on nodes that are ready in time."
  def two(dir, mod, left, right, opts \\ []),
    do: booted(fn -> TwoNodes.run(dir, mod, left, right, opts) end, @boots)

  @doc "`GlaPlus.ThreeNodes.run/4` on nodes that are ready in time."
  def three(dir, mod, funs, opts \\ []),
    do: booted(fn -> ThreeNodes.run(dir, mod, funs, opts) end, @boots)

  # `:peer` gives a node 15 seconds to boot and a call of the harness 5
  # seconds, which is not enough on a very busy machine. One that has no
  # local ports left cannot start a node or connect two. It is the harness
  # that exits or raises then, before the functions run or while it asks for
  # their results: what a function does is a result and is returned. So no
  # outcome is hidden by another try, and a run that does not finish is none
  # of these.
  defp booted(run, tries) do
    run.()
  catch
    kind, reason when tries > 1 ->
      if gave_up?(kind, reason, __STACKTRACE__) do
        Process.sleep(2_000)
        booted(run, tries - 1)
      else
        :erlang.raise(kind, reason, __STACKTRACE__)
      end
  end

  defp gave_up?(:exit, :timeout, stack), do: in_stack?(stack, :peer, :start_it)
  defp gave_up?(:exit, {:boot_failed, _}, stack), do: in_stack?(stack, :peer, :start_it)

  defp gave_up?(:exit, {:timeout, {:gen_server, :call, [_, {:call, _, _, _} | _]}}, stack),
    do: in_stack?(stack, :peer, :call)

  # (`true = :peer.call(peer, Node, :connect, [node])`)
  defp gave_up?(:error, {:badmatch, false}, [{mod, _, _, _} | _]),
    do: mod in [TwoNodes, ThreeNodes]

  defp gave_up?(_, _, _), do: false

  defp in_stack?(stack, mod, fun), do: Enum.any?(stack, &match?({^mod, ^fun, _, _}, &1))

  @doc "Every one of `seen` is one of `outcomes`, the model's."
  def among(seen, outcomes) do
    case Enum.uniq(seen) -- outcomes do
      [] ->
        :ok

      outside ->
        flunk("""
        the real runs gave what the model has not:
          #{lines(outside)}
        all #{length(seen)} runs, with their counts:
          #{inspect(Enum.frequencies(seen), limit: :infinity)}
        the model has:
          #{lines(outcomes)}
        """)
    end
  end

  @doc """
  Calls `run` until it gives `wanted`, at most `tries` times. Each result
  before it has to be allowed: one of a list, or one for which a function
  is true. Returns all the results.
  """
  def shows(run, wanted, allowed, tries \\ @tries) do
    seen =
      Enum.reduce_while(1..tries, [], fn _, seen ->
        result = run.()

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
  # moment after it, and the next case could find their names taken. What
  # is registered by others meanwhile (OTP's own code servers and the like)
  # does not go away and is no name of a fixture.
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
  `run` gives `expected`. One that does not is made again only if a
  process on one of the schedulers of this VM, which sleeps for 5 ms again
  and again, was once late by `margin` ms or more.
  """
  def on_time(expected, margin, run, tries \\ @tries) do
    {result, late} = with_lateness(run)

    cond do
      result == expected ->
        result

      late >= margin and tries > 1 ->
        on_time(expected, margin, run, tries - 1)

      true ->
        flunk("""
        the BEAM gave
          #{inspect(result, limit: :infinity)}
        and not
          #{inspect(expected, limit: :infinity)}
        (this VM was late by #{late} ms at most, with a margin of #{margin} ms)
        """)
    end
  end

  defp with_lateness(run) do
    me = self()

    watches =
      for n <- 1..:erlang.system_info(:schedulers_online) do
        :erlang.spawn_opt(fn -> watch(me, 0) end, [:link, {:scheduler, n}])
      end

    result = run.()
    for p <- watches, do: send(p, :late?)
    {result, Enum.max(for _ <- watches, do: receive(do: ({:late, ms} -> ms)))}
  end

  defp watch(to, late) do
    before = System.monotonic_time(:millisecond)

    receive do
      :late? -> send(to, {:late, later(late, before)})
    after
      5 -> watch(to, later(late, before))
    end
  end

  defp later(late, before), do: max(late, System.monotonic_time(:millisecond) - before - 5)

  defp lines(terms), do: Enum.map_join(terms, "\n  ", &inspect(&1, limit: :infinity))
end
