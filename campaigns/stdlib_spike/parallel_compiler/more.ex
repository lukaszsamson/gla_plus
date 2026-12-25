# Two more ways into the unmodified Kernel.ParallelCompiler.
defmodule Spike.PC.More do
  # writes to disk: a module somebody waits for is loaded by a process of
  # its own (load_module/3)
  def to_path(files, max) do
    {:ok, modules, _} =
      Kernel.ParallelCompiler.compile_to_path(files, "out",
        return_diagnostics: true,
        max_concurrency: max
      )

    {:ok, Enum.sort(modules)}
  end

  # a file whose module needs ModA from a task of pmap/2, and one that defines it
  def file(:uses_pmap, done) do
    [:found] =
      Kernel.ParallelCompiler.pmap(
        [ModA],
        &Kernel.ErrorHandler.ensure_compiled(&1, :module, :hard, nil)
      )

    done.(:uses_pmap, :lexical)
    :ok
  end

  def file(file, done), do: Spike.PC.Stubs.file(file, done)

  def checker_get, do: {:parent, :checker}
  def process_info(_pid, :error_handler), do: {:error_handler, Kernel.ErrorHandler}
  # (Task.async/1 asks for this one: a stub holds for library code too)
  def process_info(_pid, :registered_name), do: []
  def process_info(_pid, :current_stacktrace), do: {:current_stacktrace, []}

  # load_module/3 starts its process with `monitor: [tag: {:module_loaded, module}]`,
  # which GLA+ does not have. Here the process sends that message itself, as
  # its last act: the message is there a moment before the process has ended.
  def load_module(module, _binary, _dest) do
    parent = self()
    spawn(fn -> send(parent, {{:module_loaded, module}, :ref, :process, self(), :normal}) end)
  end

  def ok1(_), do: :ok
  def ok3(_, _, _), do: :ok
  def join(_a, _b), do: "path"

  def to_path_ok(view), do: view.result.c1 == {:ok, {:ok, [ModA, ModB]}}
  def pmap_ok(view), do: view.result.c1 == {:ok, {:ok, [ModA]}}
end
