defmodule Campaign.Loading do
  def run(files) do
    :loads = :ets.new(:loads, [:public, :named_table])
    {:ok, modules} = Spike.PC.More.to_path(files, 2)
    {modules, :ets.lookup(:loads, ModA), :ets.lookup(:loads, :early)}
  end

  def file(file, done) when file in [:needs_a, :needs_a_2] do
    if :ets.lookup(:loads, ModA) == [] do
      :found = Kernel.ErrorHandler.ensure_compiled(ModA, :module, :hard, nil)
    end

    if :ets.lookup(:loads, ModA) == [], do: :ets.insert(:loads, {:early, file})
    done.(file, :lexical)
    :ok
  end

  def file(f, done), do: Spike.PC.Stubs.file(f, done)

  def load(ModA, _path, "beam") do
    true = :ets.insert_new(:loads, {ModA, :loaded})
    {:module, ModA}
  end

  def skip_load(ModA, _path, "beam"), do: {:error, :on_load_failure}

  def ready(view), do: match?({:ok, {[ModA], _, []}}, view.result.c1)

  def expected(view, loaded), do: view.result.c1 == {:ok, {[ModA], loaded, []}}
end
