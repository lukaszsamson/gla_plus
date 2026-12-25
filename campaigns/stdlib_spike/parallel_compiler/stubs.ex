# What the unmodified Kernel.ParallelCompiler and Kernel.ErrorHandler of
# the installed Elixir call, replaced for the model. A "file" is an atom;
# compiling it runs the steps that program/1 gives for it.
defmodule Spike.PC.Stubs do
  # :elixir_compiler.file/2: runs the file's steps, then the callback that
  # reports the file (each_file/3 of the real module)
  def file(file, done) do
    Enum.each(Spike.PC.program(file), &step(file, &1))
    done.(file, :lexical)
    :ok
  end

  # a module: its body needs others, and then it is defined
  # (elixir_module:compile/4: the message and the ack are the real ones)
  defp step(file, {:defmodule, module, needs}) do
    Process.put(:spike_defining, [module])
    Enum.each(needs, &need/1)
    ref = make_ref()
    {parent, _} = Process.get(:elixir_compiler_info)
    send(parent, {:module_available, self(), ref, file, module, "beam", loaded?()})

    receive do
      {^ref, :ack} -> :ok
    end

    Process.put(:spike_defining, [])
  end

  # {path, force_load?}: compile/2 loads the module at once
  defp loaded?, do: elem(Process.get(:elixir_compiler_dest), 1)

  # the real waiting side: Kernel.ErrorHandler.ensure_compiled/4
  defp need({module, deadlock}) do
    case Kernel.ErrorHandler.ensure_compiled(module, :module, deadlock, nil) do
      :found -> :ok
      # Code.ensure_compiled/1 returns an error, and the code goes on
      _ when deadlock == :soft -> :ok
      other -> exit({other, module})
    end
  end

  def compiler_modules, do: Process.get(:spike_defining, [])

  def code_ensure_loaded(module), do: {:module, module}
  def process_flag(_flag, _value), do: :undefined
  def same(x), do: x
  def checker_start(_opts), do: {:ok, :checker}
  def checker_put(_pid, _cache), do: :ok
  def checker_stop(_cache), do: :ok
  def checker_verify(_cache, _modules), do: {[], []}
  def write(_dev, _text), do: :ok
  def print_error(_file, _position, _kind, _reason, _stack), do: :ok
  def to_error(file, kind, reason, _stack), do: {file, kind, reason}
  # what handle_deadlock/2 and return_error/4 print with
  def process_info(_pid, :current_stacktrace), do: {:current_stacktrace, []}
  def length(_string), do: 1
  def pad_leading(string, _n), do: string
end

defmodule Spike.PC do
  # b needs what a defines
  def program(:one_a), do: [{:defmodule, ModA, []}]
  def program(:one_b), do: [{:defmodule, ModB, [{ModA, :raise}]}]
  # each needs the other
  def program(:cyc_a), do: [{:defmodule, ModA, [{ModB, :hard}]}]
  def program(:cyc_b), do: [{:defmodule, ModB, [{ModA, :hard}]}]
  # each needs the other, one of them only asks (Code.ensure_compiled/1)
  def program(:soft_a), do: [{:defmodule, ModA, [{ModB, :soft}]}]
  # nobody defines ModX
  def program(:typo), do: [{:defmodule, ModA, [{ModX, :hard}]}]

  def compile(files, max), do: compile(files, max, [])

  def compile(files, max, opts) do
    case Kernel.ParallelCompiler.compile(
           files,
           [return_diagnostics: true, max_concurrency: max] ++ opts
         ) do
      {:ok, modules, _info} -> {:ok, Enum.sort(modules)}
      {:error, errors, _info} -> {:error, errors}
    end
  end
end

defmodule Spike.PC.Props do
  def both_compiled(view), do: view.result.c1 == {:ok, {:ok, [ModA, ModB]}}
  def refused(view), do: match?({:ok, {:error, _}}, view.result.c1)
end
