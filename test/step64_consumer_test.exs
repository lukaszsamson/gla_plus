defmodule GlaPlus.Step64ConsumerTest do
  @moduledoc """
  GLA+ as a dependency of somebody else's project: the package as
  `mix hex.build` makes it, unpacked, as a `only: [:dev, :test]`
  dependency of one application of an umbrella; the server it checks is
  in a sibling application, and both have a `lib/worker.ex`.

  `mix gla.check` from the umbrella's root and from the application,
  the replay of the counterexample, and `mix test` in the application
  (`GlaPlus.Check.run/1` from ExUnit), and laws that the sibling
  application ships as data, without depending on GLA+, run on this
  application's implementations (`GlaPlus.Laws.check!/1`).
  """
  use ExUnit.Case, async: false

  @moduletag :tlc
  @moduletag timeout: 900_000

  @fixture "test/fixtures/consumer_umbrella"

  # mix for the other project: nothing of this one's environment
  defp mix(dir, args, env \\ "dev") do
    System.cmd("mix", args,
      cd: dir,
      stderr_to_stdout: true,
      env: [
        {"MIX_ENV", env},
        {"MIX_BUILD_ROOT", nil},
        {"MIX_BUILD_PATH", nil},
        {"MIX_DEPS_PATH", nil},
        {"MIX_EXS", nil},
        {"GLA_PRIV", nil}
      ]
    )
  end

  setup_all do
    tmp = Path.join(System.tmp_dir!(), "gla_consumer_#{System.unique_integer([:positive])}")
    File.rm_rf!(tmp)
    package = Path.join(tmp, "gla_plus")
    {out, 0} = System.cmd("mix", ["hex.build", "--unpack", "-o", package], stderr_to_stdout: true)
    assert File.exists?(Path.join(package, "mix.exs")), out

    umbrella = Path.join(tmp, "umb")

    for file <- Path.wildcard(Path.join(@fixture, "**/*.txt")) do
      to = Path.join(umbrella, file |> Path.relative_to(@fixture) |> String.trim_trailing(".txt"))
      File.mkdir_p!(Path.dirname(to))
      File.write!(to, file |> File.read!() |> String.replace("GLA_PLUS_PATH", package))
    end

    on_exit(fn -> File.rm_rf!(tmp) end)
    %{umbrella: umbrella, consumer: Path.join(umbrella, "apps/consumer")}
  end

  @tag :full
  test "from the umbrella's root: the pass, the counterexample with each application's own file",
       %{umbrella: umbrella} do
    {out, status} = mix(umbrella, ["gla.check", "apps/consumer/gla/repaired.exs", "--exhaustive"])
    assert status == 0, out
    assert out =~ "PASS  (exhaustive"

    {out, status} = mix(umbrella, ["gla.check", "apps/consumer/gla/lost_update.exs"])
    assert status == 1, out
    assert out =~ "COUNTEREXAMPLE  NoLostIncrement"
    assert out =~ "(apps/provider/lib/worker.ex:11)"
    assert out =~ "(apps/consumer/lib/worker.ex:3)"
  end

  test "from the application: the counterexample and its replay on the BEAM",
       %{consumer: consumer} do
    {out, status} = mix(consumer, ["gla.check", "gla/lost_update.exs", "--replay"])
    assert status == 1, out
    assert out =~ "(../provider/lib/worker.ex:11)"
    assert out =~ "(lib/worker.ex:3)"
    assert out =~ "replay: elixir _gla/runs/umb_lost_update/replay.exs"

    {out, status} =
      System.cmd("elixir", ["_gla/runs/umb_lost_update/replay.exs"],
        cd: consumer,
        stderr_to_stdout: true
      )

    assert status == 0, out
    assert out =~ "counter: state 1"
    assert out =~ "REPRODUCED"
  end

  @tag :full
  test "mix test in the application: checks run from ExUnit", %{consumer: consumer} do
    {out, status} = mix(consumer, ["test"], "test")
    assert status == 0, out
    assert out =~ "4 passed" or out =~ "4 tests, 0 failures", out
  end
end
