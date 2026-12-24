defmodule GlaPlus.Step182ReplayForwardTest do
  @moduledoc """
  Replay of scenarios whose servers name servers that are listed later.

  In the model all processes and their pids are there from the start and
  every `init/1` is a step like any other. The script for one node does
  the same: it did not compile for such a scenario, because it started
  the servers in the order of the list, and each ran its `init/1` then.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000

  @bounds %{max_mailbox: 4, min_int: 0, max_int: 5}

  # The cache reads the store in its init/1, and the store is after it.
  defp cache(name, property, expect) do
    %{
      name: name,
      files: ["test/fixtures/replay_forward.ex"],
      servers: [cache: {Fix.Forward.Cache, {:pid, :store}}, store: {Fix.Forward.Store, 0}],
      clients: [
        writer: {Fix.Forward, :write, [{:pid, :store}]},
        reader: {Fix.Forward, :read, [{:pid, :cache}]}
      ],
      bounds: @bounds,
      finally: [{Fix.Forward, property}],
      replay: expect
    }
  end

  # A server and a state machine that name each other.
  defp mutual(name) do
    %{
      name: name,
      files: ["test/fixtures/replay_forward.ex"],
      servers: [server: {Fix.Forward.Server, {:pid, :machine}}],
      statems: [machine: {Fix.Forward.Machine, {:pid, :server}}],
      clients: [
        ann: {Fix.Forward, :ask, [{:pid, :server}]},
        ben: {Fix.Forward, :ask, [{:pid, :machine}]}
      ],
      bounds: @bounds,
      replay: [ann: :waiting, ben: :waiting]
    }
  end

  defp counterexample(scenario, property) do
    r = Check.run(scenario)
    assert r.kind == :counterexample and r.property =~ property, Check.format(r)
    r
  end

  defp replay(r, scenario, expect \\ []) do
    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario, expect))
    {out, status} = System.cmd("elixir", [path], stderr_to_stdout: true)
    {status, out |> String.split("\n", trim: true) |> List.last(), out}
  end

  test "init/1 calls a server that is listed later, before and after a write" do
    # the same program twice: what the cache has is decided by the moment
    # its init/1 runs in the trace
    for {name, property, n} <- [
          {"forward_stale", :not_stale, 0},
          {"forward_fresh", :not_fresh, 1}
        ] do
      scenario =
        cache(name, property, cache: {:state, {{:pid, :store}, n}}, reader: {:ok, n})

      r = counterexample(scenario, "Fix.Forward.#{property}/1")
      assert {0, "REPRODUCED", _} = replay(r, scenario)

      # (the pid in an expected value is compared, not left out)
      assert {1, "NOT REPRODUCED", _} =
               replay(r, scenario, cache: {:state, {{:pid, :cache}, n}})
    end
  end

  test "a server and a state machine that name each other" do
    scenario = mutual("forward_mutual")
    r = counterexample(scenario, "NoWaitCycle")
    assert {0, "REPRODUCED", out} = replay(r, scenario)
    assert out =~ "ann: :waiting" and out =~ "ben: :waiting"
  end

  test "init/1 gives no server because of what a later one answers" do
    scenario = %{
      name: "forward_picky",
      files: ["test/fixtures/replay_forward.ex"],
      servers: [picky: {Fix.Forward.Picky, {:pid, :store}}, store: {Fix.Forward.Store, 0}],
      clients: [writer: {Fix.Forward, :write, [{:pid, :store}]}],
      bounds: @bounds,
      replay: [picky: {:exit, {:written, 1}}]
    }

    r = counterexample(scenario, "NoCrash")
    assert {0, "REPRODUCED", _} = replay(r, scenario)
  end

  @tag :full
  test "the same on two nodes" do
    scenario =
      Map.put(
        cache("forward_nodes", :not_fresh, cache: {:state, {{:pid, :store}, 1}}),
        :nodes,
        left: [:cache, :reader],
        right: [:store, :writer]
      )

    r = counterexample(scenario, "Fix.Forward.not_fresh/1")
    assert {0, "REPRODUCED", _} = replay(r, scenario)

    assert {1, "NOT REPRODUCED", _} =
             replay(r, scenario, cache: {:state, {{:pid, :cache}, 1}})

    scenario =
      Map.put(mutual("forward_nodes_mutual"), :nodes,
        left: [:server, :ann],
        right: [:machine, :ben]
      )

    r = counterexample(scenario, "Deadlock")
    assert {0, "REPRODUCED", _} = replay(r, scenario)
  end
end
