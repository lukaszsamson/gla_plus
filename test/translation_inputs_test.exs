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
