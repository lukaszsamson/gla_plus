# elixir mutants.exs OUT_DIR: builds a copy of each upstream module with
# one line changed, to see that the scenarios can fail. Loaded by nobody:
# the scenarios *_mutant.exs read the beams through ebin:.
[out] = System.argv()
lib = Path.join([to_string(:code.lib_dir(:elixir)), "lib"])
Code.put_compiler_option(:debug_info, true)
Code.put_compiler_option(:ignore_module_conflict, true)

for {dir, file, mod, from, to} <- [
      # a task started for each one delivered and one more
      {"stream", "task/supervised.ex", Task.Supervised,
       "stream_deliver({:cont, acc}, max + 1, spawned,",
       "stream_deliver({:cont, acc}, max + 2, spawned,"},
      # a module that is already there is waited for
      {"compiler", "kernel/parallel_compiler.ex", Kernel.ParallelCompiler,
       "if not is_list(available_or_pending) or on in defining do", "if on in defining do"}
    ] do
  path = Path.join(lib, file)
  source = File.read!(path)
  [_, _] = String.split(source, from)
  mods = Code.compile_string(String.replace(source, from, to), path)
  File.mkdir_p!(Path.join(out, dir))
  File.write!(Path.join([out, dir, "#{mod}.beam"]), mods[mod])
end
