defmodule GlaPlus.TwoNodesAutoConnectTest do
  # `auto_connect:` of GlaPlus.TwoNodes on real nodes.
  use ExUnit.Case, async: false
  alias GlaPlus.{RealRuns, TwoNodes}

  @moduletag timeout: 600_000

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_auto_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, ["test/fixtures/auto_connect.ex"])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  test "by default a send makes the link again", %{dir: dir} do
    assert RealRuns.two(dir, Fix.AutoConnect, :cuts, :waits) ==
             {{:ok, {[:right], [:right]}}, {:ok, :hi}}
  end

  test "auto_connect: false: only Node.connect/1 does", %{dir: dir} do
    assert RealRuns.two(dir, Fix.AutoConnect, :cuts, :waits, auto_connect: false) ==
             {{:ok, {[], [:right]}}, {:ok, :nothing}}
  end
end
