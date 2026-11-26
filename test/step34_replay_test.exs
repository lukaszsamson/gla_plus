defmodule GlaPlus.Step34ReplayTest do
  @moduledoc """
  A counterexample as a script for the BEAM: the model's trace of the
  NimblePool mutant (a pool that ignores a client's death) is written out
  as a standalone script that runs the same clients as real processes, one
  at a time in the order of the trace. On the mutant it ends as the model
  said; on the real NimblePool, with the same schedule, it does not.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, Replay, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag :capture_log
  @moduletag timeout: 1_800_000
  @compile {:no_warn_undefined, [Fix.NpClient, Fix.NpWorker, NimblePool]}

  test "the lost worker, replayed on the mutant and on the real pool" do
    control = Upstream.ebin(:nimble_pool)
    mutant = Upstream.nimble_pool_ignores_down_ebin()
    Loader.compile_file("test/fixtures/npool.ex")

    scenario = %{
      name: "npool_replay",
      files: ["test/fixtures/npool.ex"],
      ebin: [mutant],
      modules: [NimblePool],
      servers: [pool: {NimblePool, {Fix.NpWorker, :pool_state, 1, false, nil, -1}}],
      clients: [
        c1: {Fix.NpClient, :use_and_tell, [{:pid, :pool}, {:pid, :c2}]},
        c2: {Fix.NpClient, :ask_and_die, [{:pid, :pool}, {:pid, :c4}]},
        c3: {Fix.NpClient, :use, [{:pid, :pool}]},
        c4: {Fix.NpClient, :kill, []}
      ],
      expect_exit: [c2: :killed],
      bounds: %{max_mailbox: 6, min_int: -1, max_int: 20, max_timer_fires: 0}
    }

    r = Check.run(scenario)
    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)

    # in the model's last state c3 waits for a worker that went to the
    # client that was killed
    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario, c3: :waiting, c2: {:exit, :killed}))

    {out, status} = System.cmd("elixir", ["-pa", mutant, path], stderr_to_stdout: true)
    assert status == 0, out
    assert out =~ "c3: :waiting"
    assert out =~ "REPRODUCED"

    # the control: the same schedule on NimblePool 1.1.0
    {out, status} = System.cmd("elixir", ["-pa", control, path], stderr_to_stdout: true)
    assert status == 1, out
    assert out =~ "c3: {:ok, {:used, :worker}}"
    assert out =~ "NOT REPRODUCED"
  end
end
