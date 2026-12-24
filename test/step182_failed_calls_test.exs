defmodule GlaPlus.Step182FailedCallsTest do
  @moduledoc """
  What a trace calls a call, or a start, that ends without an answer. The
  text was "callee is dead" for all of them inside one node.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000

  # the line of the client that ends its call or start
  defp line(name, fun, args, timeouts) do
    r =
      Check.run(%{
        name: "failed_calls_#{name}",
        files: ["test/fixtures/failed_calls.ex"],
        servers: [server: {Fix.FailedCalls.Server, 0}],
        clients: [client: {Fix.FailedCalls, fun, args}],
        bounds: %{
          max_mailbox: 4,
          min_int: 0,
          max_int: 200,
          max_spawns: 1,
          max_call_timeouts: timeouts
        },
        clock: :quiet,
        allow_crash: true,
        finally: [{Fix.FailedCalls, :no_end}]
      })

    assert r.kind == :counterexample and r.property =~ "no_end", Check.format(r)
    [_begins, line | _] = for s <- r.trace, String.trim(s.proc) == "client", do: s.text
    line
  end

  test "a call that times out, whether or not its caller goes on" do
    args = [{:pid, :server}, :no_answer]
    reason = "{:timeout, {GenServer, :call, [#PID<server>, :no_answer, 100]}}"
    assert line("timeout", :call, args, 1) == "the call times out, EXITS with " <> reason

    assert line("timeout_caught", :caught, args, 1) ==
             "the call times out, the call exits with " <> reason
  end

  test "a server that dies, also with the reason :timeout" do
    for {name, fun, why, ends} <- [
          {"death", :call, :boom, "EXITS"},
          {"death_caught", :caught, :timeout, "the call exits"}
        ] do
      # (a timeout is possible in the second, and is not what happened)
      assert line(name, fun, [{:pid, :server}, {:stop, why}], 1) ==
               "callee is dead, #{ends} with {#{inspect(why)}, {GenServer, :call, [#PID<server>, {:stop, #{inspect(why)}}, 100]}}"
    end
  end

  test "a start that times out" do
    assert line("start", :start, [], 1) == "the start times out, spawned1 is killed"
  end
end
