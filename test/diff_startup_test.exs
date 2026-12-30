defmodule GlaPlus.DiffStartupTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Diff

  test "a timeout while booting a real peer or starting Elixir is incomplete" do
    trial = fn _ -> flunk("trial ran before startup finished") end
    assert {:incomplete, "peer timed out after 0 ms (boot)"} = Diff.peer(trial, 0)

    assert {:incomplete, "peer timed out after 0 ms (ensure_all_started)"} =
             Diff.peer(trial, 30_000, 0)
  end

  test "the boot timeout handler does not catch exits from user code" do
    assert catch_exit(Diff.peer(fn _ -> exit(:timeout) end)) == :timeout
  end
end
