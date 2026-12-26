defmodule GlaPlus.TranslationInputsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Compiler, Emit, Loader, Scenario}

  @moduletag :tmp_dir

  # Keep the second version loaded while selecting either BEAM from disk.
  defp versions(dir) do
    for value <- [:before_edit, :after_edit] do
      file = Path.join(dir, "client.ex")
      File.write!(file, "defmodule Fix.EditedClient do\n  def run, do: #{inspect(value)}\nend")
      [{Fix.EditedClient, bin}] = Loader.compile_file(file)
      bin
    end
  end

  test "emitting again in the same process reads the replacement at the same path", %{
    tmp_dir: dir
  } do
    [first, second] = versions(dir)

    scenario =
      Scenario.new(%{
        name: "edited_client",
        ebin: [dir],
        modules: [Fix.EditedClient],
        clients: [alice: {Fix.EditedClient, :run, []}]
      })

    emit = fn bin ->
      File.write!(Path.join(dir, "Elixir.Fix.EditedClient.beam"), bin)
      {text, _} = Emit.code(scenario)
      text
    end

    before = emit.(first)
    assert before =~ "before_edit"
    refute before =~ "after_edit"
    later = emit.(second)
    assert later =~ "after_edit"
    refute later =~ "before_edit"
    assert emit.(first) == before
  end

  test "restarting for a closure with effects does not affect the next translation" do
    Loader.compile_file("test/fixtures/tryfx.ex")

    emit = fn clients ->
      Scenario.new(%{
        name: "closures",
        modules: [Fix.Hof, Fix.TryFx],
        clients: clients
      })
      |> Emit.code()
    end

    quiet = [alice: {Fix.Hof, :quiet, [[1, 2]]}]

    active = [
      alice: {Fix.Hof, :map, [{:pid, :bob}, [1, 2]]},
      bob: {Fix.TryFx, :notes, [2, []]}
    ]

    assert {before, %{effect_closures: false}} = emit.(quiet)
    assert {_, %{effect_closures: true}} = emit.(active)
    assert {^before, %{effect_closures: false}} = emit.(quiet)
  end

  test "a translation distinguishes an ebin override from the code path", %{tmp_dir: dir} do
    [first, _] = versions(dir)
    File.write!(Path.join(dir, "Elixir.Fix.EditedClient.beam"), first)

    Compiler.with_inputs(fn ->
      assert :before_edit in Compiler.module_atoms(Fix.EditedClient, [dir])
      assert :after_edit in Compiler.module_atoms(Fix.EditedClient)
      refute :after_edit in Compiler.module_atoms(Fix.EditedClient, [dir])
    end)
  end
end
