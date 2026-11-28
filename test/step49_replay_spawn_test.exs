defmodule GlaPlus.Step49ReplaySpawnTest do
  @moduledoc """
  Replay of a counterexample whose processes are started during the run:
  a GenServer and two workers started with `spawn_link`. The script runs
  on one scheduler with itself at the highest priority and traces
  spawns, so a new process is suspended before it has run anything and
  takes its turns like the others.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Replay}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000
  @compile {:no_warn_undefined, [Fix.RS]}

  test "a lost update between two started workers: fine when left alone, lost when replayed" do
    Loader.compile_file("test/fixtures/replay_spawn.ex")

    scenario = %{
      name: "replay_spawn",
      files: ["test/fixtures/replay_spawn.ex"],
      clients: [c1: {Fix.RS, :run, []}],
      bounds: %{max_mailbox: 4, min_int: 0, max_int: 50, max_spawns: 3}
    }

    r = Check.run(scenario)
    assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
    assert Enum.any?(r.trace, &(String.trim(&1.proc) == "spawned3"))

    # left to itself the program is fine
    plain =
      for _ <- 1..10 do
        {pid, ref} = spawn_monitor(fn -> exit({:value, Fix.RS.run()}) end)
        receive(do: ({:DOWN, ^ref, _, ^pid, x} -> x))
      end

    assert Enum.count(plain, &(&1 == {:value, :fine})) >= 8

    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario, c1: {:exit, :lost_update}))

    for _ <- 1..3 do
      {out, status} = System.cmd("elixir", [path], stderr_to_stdout: true)
      assert status == 0, out
      assert out =~ "c1: {:exit, :lost_update}"
      assert out =~ "REPRODUCED" and not (out =~ "NOT REPRODUCED")
      refute out =~ "does not exist"
    end
  end
end
