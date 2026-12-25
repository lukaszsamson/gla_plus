defmodule GlaPlus.ShorterTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Shorter}
  @moduletag :full
  @moduletag :tlc

  test "TLC finds another violation on the same input without changing the original witness" do
    r =
      Check.run(%{
        name: "shorter",
        files: ["test/fixtures/shorter.ex"],
        clients: [alice: {Fix.Shorter, :run, []}],
        search: {:random, runs: 5, depth: 20, seed: 1}
      })

    assert r.kind == :counterexample and r.property == "NoCrash"
    raw = File.read!(Path.join(r.dir, "MC.out"))
    assert {:error, _} = Shorter.run(%{r | search: :exhaustive}, 10)
    assert {:error, _} = Shorter.run(%{r | trace: tl(r.trace)}, 10)
    assert {:ok, alt} = Shorter.run(r, 15)
    assert length(alt.trace) < length(r.trace)
    assert Shorter.format(r, alt) =~ "different cause"
    assert File.read!(Path.join(r.dir, "MC.out")) == raw

    for name <- ~w(GlaCode.tla MC.tla GlaKernel.tla MC.cfg) do
      assert File.read!(Path.join(r.dir, name)) == File.read!(Path.join(alt.dir, name))
    end

    assert {{:invariant, "NoCrash"}, steps} =
             Check.random_trace(File.read!(Path.join(alt.dir, "MC.out")))

    assert steps == alt.trace
  end
end
