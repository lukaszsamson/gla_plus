defmodule Campaign.Verify do
  alias Module.ParallelChecker

  def run(slots) do
    {:ok, {server, _} = cache} = ParallelChecker.start_link(max_concurrency: slots)
    ref = Process.monitor(server)

    for mod <- [ModA, ModB] do
      :ok = register({self(), cache}, mod)
    end

    {[], []} = ParallelChecker.verify(cache, [])
    ParallelChecker.stop(cache)

    receive do
      {:DOWN, ^ref, :process, ^server, :normal} -> collect([], [], 0)
    end
  end

  def register(owner, mod) do
    map = %{
      module: mod,
      file: "empty.ex",
      line: 1,
      compile_opts: [],
      definitions: [],
      attributes: [],
      defines_behaviour: false,
      impls: [],
      deprecated: [],
      after_verify: [{__MODULE__, :verified}]
    }

    :ok = ParallelChecker.spawn(owner, mod, map, %{}, [], false)
  end

  def compile(files) do
    {:ok, modules, _} =
      Kernel.ParallelCompiler.compile(files, max_concurrency: 1, return_diagnostics: true)

    {Enum.sort(modules), collect([], [], 0)}
  end

  def checked(view), do: view.result.c1 == {:ok, {[ModA], {1, [ModA]}}}

  def verified(mod) do
    {owner, _} = Process.get(:elixir_compiler_info)
    send(owner, {:checking, mod})
    send(owner, {:verified, mod})
  end

  defp collect(active, done, peak) do
    receive do
      {:checking, mod} ->
        collect([mod | active], done, max(peak, length(active) + 1))

      {:verified, mod} ->
        true = mod in active
        collect(List.delete(active, mod), [mod | done], peak)
    after
      0 ->
        [] = active
        {peak, Enum.sort(done)}
    end
  end

  def both(view, limit) do
    match?({:ok, {peak, [ModA, ModB]}} when peak >= 1 and peak <= limit, view.result.c1)
  end

  # A file registers its checker before reporting the module to the compiler.
  def program(:one_a) do
    :ok = register(ParallelChecker.get(), ModA)
    [{:defmodule, ModA, []}]
  end
end

# Only bridge proc_lib startup to the supported GenServer callbacks.
# The caller can continue as soon as init_ack runs, before enter_loop.
defmodule Campaign.CheckerServer do
  alias Module.ParallelChecker

  def start(ParallelChecker, :init, [options]) do
    {:ok, pid} = GenServer.start_link(__MODULE__, {self(), options})

    receive do
      {:ack, ^pid, result} -> result
    end
  end

  def init({parent, opts}) do
    Process.put(:starter, parent)
    {:ok, nil, {:continue, opts}}
  end

  def handle_continue(opts, nil), do: ParallelChecker.init(opts)

  def ack(result) do
    send(Process.get(:starter), {:ack, self(), result})
    :ok
  end

  def enter(ParallelChecker, [], state), do: {:noreply, state}

  defdelegate handle_call(msg, from, state), to: ParallelChecker
  defdelegate handle_info(msg, state), to: ParallelChecker
  defdelegate handle_cast(msg, state), to: ParallelChecker
  def config(:infer_signatures), do: false
  def option(:no_warn_undefined), do: []
  def warnings(_, _, _, [], _, _), do: []
  def behaviours(_, _, _, [], [], []), do: []
  def schedulers(:schedulers_online), do: 2
end
