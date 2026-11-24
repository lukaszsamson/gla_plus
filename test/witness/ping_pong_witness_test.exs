defmodule GlaPlus.PingPongWitnessTest do
  @moduledoc """
  The ping-pong deadlock on the BEAM. The servers run unmodified; their
  "peer" is a gate that forwards each :ping to the other server only once
  both pings have been issued, i.e. once both servers are inside :start.
  """
  use ExUnit.Case, async: false

  @compile {:no_warn_undefined, [Fix.Ping, Fix.PingClient, Fix.PingFixed, Fix.PingFixedClient]}

  setup_all do
    GlaPlus.Loader.compile_file("test/fixtures/ping_pong.ex")
    GlaPlus.Loader.compile_file("test/fixtures/ping_pong_fixed.ex")
    :ok
  end

  # Holds `n` messages, then forwards each to the server that did not send it.
  defp gate(n, sender_of) do
    spawn_link(fn ->
      {a, b} =
        receive do
          {:servers, a, b} -> {a, b}
        end

      held = for _ <- 1..n, do: receive(do: ({:"$gen_call", _, _} = msg -> msg))
      for msg <- held, do: send(if(sender_of.(msg) == a, do: b, else: a), msg)
      Process.sleep(:infinity)
    end)
  end

  defp wait_until(fun, deadline \\ System.monotonic_time(:millisecond) + 5_000) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) > deadline ->
        false

      true ->
        Process.sleep(1)
        wait_until(fun, deadline)
    end
  end

  defp blocked_in_call?(pid) do
    {:current_function, mfa} = Process.info(pid, :current_function)
    match?({:gen, :do_call, _}, mfa)
  end

  test "buggy: both servers end up waiting for each other, each with the other's ping queued" do
    g = gate(2, fn {:"$gen_call", {pid, _}, :ping} -> pid end)
    {:ok, a} = GenServer.start(Fix.Ping, g)
    {:ok, b} = GenServer.start(Fix.Ping, g)
    send(g, {:servers, a, b})

    clients = for s <- [a, b], do: spawn(fn -> Fix.PingClient.start(s) end)

    # Polling only observes the stuck state; the schedule was forced by the gate.
    assert wait_until(fn ->
             Enum.all?([a, b], fn s ->
               blocked_in_call?(s) and
                 Process.info(s, :message_queue_len) == {:message_queue_len, 1}
             end)
           end)

    assert Enum.all?(clients, &Process.alive?/1)
    for p <- clients ++ [a, b], do: Process.exit(p, :kill)
  end

  test "repaired: with both starts in flight, both clients get :pong" do
    # The repaired servers never wait, so no gate is needed to show progress.
    {:ok, a} = GenServer.start_link(Fix.PingFixed, nil)
    {:ok, b} = GenServer.start_link(Fix.PingFixed, a)
    :sys.replace_state(a, fn _ -> b end)

    tasks = for s <- [a, b], do: Task.async(fn -> Fix.PingFixedClient.start(s) end)
    assert Task.await_many(tasks, 5_000) == [:pong, :pong]
  end
end
