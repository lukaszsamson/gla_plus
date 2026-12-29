alias Campaign.{Pool, Waiters}
Code.require_file("load.exs", __DIR__)
Code.require_file("client.ex", __DIR__)
files = for file <- ["../client.ex", "client.ex"], do: Path.join(__DIR__, file)
pool_args = [worker_module: Pool, size: 1, max_overflow: 1]

for {mode, allowed} <- [death: [:killed], timeout: [:cancelled, :granted]] do
  scenario = %{
    name: "pool_waiters_#{mode}",
    files: files,
    modules: [:poolboy, :poolboy_sup],
    ebin: [Path.expand("_gla/poolboy-waiters-ebin")],
    servers: [pool: {:poolboy, {pool_args, []}}],
    clients: [c1: {Waiters, :run, [{:pid, :pool}, mode]}],
    keep_alive: [:c1],
    clock: :quiet,
    expect_exit: if(mode == :death, do: [spawned4: :killed], else: []),
    checks: [:no_leftover_monitors, :no_stray_messages],
    cover: [queued: {Waiters, :queued}],
    finally: [{Waiters, :settled}],
    observe: {Waiters, :observed},
    bounds: %{
      max_int: 5000,
      max_mailbox: 8,
      max_spawns: 6,
      max_stack: 32,
      max_call_timeouts: if(mode == :timeout, do: 1, else: 0)
    },
    timeout: 100
  }

  result = GlaPlus.Check.run(scenario)
  IO.puts(GlaPlus.Check.format(result))
  true = result.kind == :pass and result.exhaustive
  true = Enum.sort(result.terminals) == allowed

  for _ <- 1..5 do
    {:ok, pool} = :poolboy.start_link(pool_args, [])

    trial =
      Task.async(fn ->
        result = Waiters.run(pool, mode)
        {:ready, 1, 0, 0} = :poolboy.status(pool)
        result
      end)

    {outcome, survivor} = Task.await(trial)
    true = outcome in result.terminals
    ^survivor = :poolboy.checkout(pool, false)
    :ok = :poolboy.checkin(pool, survivor)
    :ok = :poolboy.stop(pool)
  end
end
