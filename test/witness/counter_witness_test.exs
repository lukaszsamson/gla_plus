defmodule GlaPlus.CounterWitnessTest do
  @moduledoc """
  Step 0, check 7b: the lost update is real on the BEAM.

  The fixtures run unmodified. A proxy stands between the clients and the
  server and forwards the raw `$gen_call` messages; it holds back writes
  until every client has read. No sleeps: the schedule is forced by
  messages only.
  """
  use ExUnit.Case, async: false

  # The fixtures are compiled at run time, not by Mix.
  @compile {:no_warn_undefined,
            [Fix.Counter, Fix.CounterClient, Fix.CounterFixed, Fix.CounterFixedClient]}

  setup_all do
    GlaPlus.Loader.compile_file("test/fixtures/counter.ex")
    GlaPlus.Loader.compile_file("test/fixtures/counter_fixed.ex")
    :ok
  end

  # Forwards calls to `server`. Requests matching `hold?` are kept until
  # `n` of them have arrived, then all are released in arrival order.
  defp proxy(server, n, hold?) do
    spawn_link(fn -> proxy_loop(server, n, hold?, []) end)
  end

  defp proxy_loop(server, n, hold?, held) do
    receive do
      {:"$gen_call", _from, req} = msg ->
        if hold?.(req) do
          held = held ++ [msg]

          if length(held) == n do
            Enum.each(held, &send(server, &1))
            proxy_loop(server, n, hold?, [])
          else
            proxy_loop(server, n, hold?, held)
          end
        else
          send(server, msg)
          proxy_loop(server, n, hold?, held)
        end
    end
  end

  defp run_clients(target, client_mod, n) do
    1..n
    |> Enum.map(fn _ -> Task.async(fn -> client_mod.increment(target) end) end)
    |> Task.await_many(5_000)
  end

  test "buggy: both reads before either write loses an increment" do
    {:ok, server} = GenServer.start_link(Fix.Counter, 0)
    # A client only writes after its read returned, so two held writes mean
    # both reads have completed.
    gate = proxy(server, 2, &match?({:write, _}, &1))

    assert run_clients(gate, Fix.CounterClient, 2) == [:ok, :ok]
    assert :sys.get_state(server) == 1
  end

  test "buggy: run one after the other, nothing is lost" do
    {:ok, server} = GenServer.start_link(Fix.Counter, 0)
    assert Fix.CounterClient.increment(server) == :ok
    assert Fix.CounterClient.increment(server) == :ok
    assert :sys.get_state(server) == 2
  end

  test "repaired: released together, both increments count" do
    {:ok, server} = GenServer.start_link(Fix.CounterFixed, 0)
    gate = proxy(server, 2, &(&1 == :inc))

    assert run_clients(gate, Fix.CounterFixedClient, 2) == [:ok, :ok]
    assert :sys.get_state(server) == 2
  end
end
