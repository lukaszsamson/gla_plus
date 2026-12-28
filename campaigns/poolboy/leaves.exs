# What a checkout that times out, and a transaction that fails, leave in the
# borrower (Laws.resources_released) and in the pool. Needs the files that
# check.exs compiles (README.md):
#
#   mix run campaigns/poolboy/leaves.exs [timeout | failure]
alias Campaign.{Pool, PoolLeaves}
alias GlaPlus.{Check, Laws}

ebin = Path.expand("_gla/poolboy/ebin")
File.mkdir_p!(ebin)

for mod <- [:poolboy, :poolboy_sup] do
  {:ok, ^mod} =
    :compile.file(to_charlist(Path.expand("_gla/poolboy/src/#{mod}.erl")), [
      :debug_info,
      {:outdir, to_charlist(ebin)}
    ])
end

Code.prepend_path(ebin)
files = for file <- ["client.ex", "leaves.ex"], do: Path.join(__DIR__, file)
Enum.each(files, &Code.require_file/1)
pool_args = [worker_module: Pool, size: 1, max_overflow: 0]

for {mode, allowed} <- [timeout: [:timed_out, :granted], failure: [:failed]],
    System.argv() == [] or to_string(mode) in System.argv() do
  {:ok, pool} = :poolboy.start_link(pool_args, [])

  runs =
    for _ <- 1..1000 do
      Task.await(
        Task.async(fn ->
          result = PoolLeaves.run(pool, mode)
          true = result in allowed
          {:messages, messages} = Process.info(self(), :messages)
          {:monitors, monitors} = Process.info(self(), :monitors)
          {result, messages != [] or monitors != []}
        end)
      )
    end

  # (the pool watches nobody when every worker is back)
  {:monitors, []} = Process.info(pool, :monitors)
  :ok = :poolboy.stop(pool)
  IO.puts("BEAM #{mode}: #{inspect(Enum.frequencies(runs))} of {result, something left}")
  false = Enum.any?(runs, &elem(&1, 1))

  scenario = %{
    name: "poolboy_leaves_#{mode}",
    files: files,
    modules: [:poolboy, :poolboy_sup],
    ebin: [ebin],
    servers: [pool: {:poolboy, {pool_args, []}}],
    clients: [alice: {PoolLeaves, :run, [{:pid, :pool}, mode]}],
    keep_alive: [:alice],
    clock: :quiet,
    invariants: [Laws.resources_released([:borrow])],
    cover_finally: for(result <- allowed, do: {result, Laws.result_in(:alice, ok: result)}),
    checks: [:no_leftover_monitors, :no_stray_messages],
    bounds: %{
      max_int: 5000,
      max_mailbox: 6,
      max_spawns: 3,
      max_stack: 30,
      max_call_timeouts: if(mode == :timeout, do: 1, else: 0)
    },
    timeout: 120
  }

  result = Check.run(scenario)
  IO.puts(Check.format(result))
  true = result.kind == :pass and result.exhaustive
end
