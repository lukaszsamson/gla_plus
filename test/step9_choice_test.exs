defmodule GlaPlus.Step9ChoiceTest do
  use ExUnit.Case, async: false
  import GlaPlus.ModelCase
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag timeout: 600_000
  @compile {:no_warn_undefined, Fix.Choice}

  defp run(name, client) do
    Check.run(%{
      name: name,
      files: ["test/fixtures/choice.ex"],
      clients: [c1: client],
      bounds: %{max_mailbox: 1, min_int: 0, max_int: 9},
      props: "scenarios/results_props.tla",
      allow_crash: true,
      observe: true
    })
  end

  test "every combination of choices is explored" do
    r = run("choice_pick_two", {Fix.Choice, :pick_two, []})
    assert r.kind == :pass

    assert terminals(r) == [
             ~s[(c1 :> <<"ok", {1, :x}>>)],
             ~s[(c1 :> <<"ok", {1, :y}>>)],
             ~s[(c1 :> <<"ok", {2, :x}>>)],
             ~s[(c1 :> <<"ok", {2, :y}>>)]
           ]
  end

  test "on the BEAM the choices can be replayed" do
    GlaPlus.Loader.compile_file("test/fixtures/choice.ex")
    Process.put(:gla_choices, [2, :x])
    assert Fix.Choice.pick_two() == {2, :x}
    assert_raise RuntimeError, fn -> Fix.Choice.pick_two() end
  after
    Process.delete(:gla_choices)
  end

  @tag :full
  test "an empty list of options is an error, not a silent dead end" do
    r = run("choice_empty", {Fix.Choice, :nothing_to_choose, [[]]})
    assert terminals(r) == ["(c1 :> <<\"exit\", {:badarg, []}>>)"]
  end
end
