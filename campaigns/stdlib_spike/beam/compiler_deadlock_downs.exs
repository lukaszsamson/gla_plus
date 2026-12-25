# elixir compiler_deadlock_downs.exs
# Two files that require each other: Kernel.ParallelCompiler reports
# the deadlock. What is left in the mailbox of the process that called it?
dir = Path.join(System.tmp_dir!(), "pc_deadlock_#{System.unique_integer([:positive])}")
File.mkdir_p!(dir)
a = Path.join(dir, "a.ex")
b = Path.join(dir, "b.ex")
File.write!(a, "defmodule SpikeA do\n  require SpikeB\nend\n")
File.write!(b, "defmodule SpikeB do\n  require SpikeA\nend\n")

{status, errors, _info} = Kernel.ParallelCompiler.compile([a, b], return_diagnostics: true)
IO.inspect({status, Enum.map(errors, & &1.message)}, label: "result")
Process.sleep(200)
{:messages, messages} = Process.info(self(), :messages)
IO.inspect(messages, label: "caller's mailbox")
File.rm_rf!(dir)
