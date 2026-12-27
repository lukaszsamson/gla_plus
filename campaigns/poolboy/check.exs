alias Campaign.{Execution, Pool}
alias GlaPlus.{Check, Laws}

dir = Path.expand("_gla/poolboy")
ebin = Path.join(dir, "ebin")
File.mkdir_p!(ebin)

for mod <- [:poolboy, :poolboy_sup] do
  {:ok, ^mod} =
    :compile.file(to_charlist(Path.join(dir, "src/#{mod}.erl")), [
      :debug_info,
      {:outdir, to_charlist(ebin)}
    ])
end

Code.prepend_path(ebin)
files = [Path.join(__DIR__, "../execution.ex"), Path.join(__DIR__, "client.ex")]
Enum.each(files, &Code.require_file/1)

pool_args = [worker_module: Pool, size: 1, max_overflow: 0]

cases = [
  race: [alice: {:transaction, []}, bob: {:transaction, []}],
  failure: [alice: {:failure, []}],
  owner_death: [alice: {:owner_death, []}],
  worker_death: [alice: {:worker_death, []}],
  handoff: [alice: {:handoff, [false]}],
  stale: [alice: {:handoff, [true]}],
  timeout: [alice: {:timeout, []}]
]

for arg <- System.argv() do
  unless Enum.any?(cases, fn {name, _} -> to_string(name) == arg end),
    do: raise("unknown Poolboy case: #{arg}")
end

for {name, calls} <- cases, System.argv() == [] or to_string(name) in System.argv() do
  {:ok, pool} = :poolboy.start_link(pool_args, [])
  {:ok, ledger} = GenServer.start_link(Execution, [])

  actual =
    calls
    |> Enum.map(fn {_, {fun, args}} ->
      Task.async(fn -> apply(Pool, fun, [pool, ledger | args]) end)
    end)
    |> Task.await_many()

  :ok = :poolboy.stop(pool)
  GenServer.stop(ledger)
  IO.inspect(actual, label: "BEAM #{name}")

  if name == :stale do
    [:overlap] = actual
  else
    true = Enum.all?(actual, &(&1 == :ok))
  end

  scenario = %{
    name: "poolboy_#{name}",
    files: files,
    modules: [:poolboy, :poolboy_sup],
    ebin: [ebin],
    servers: [pool: {:poolboy, {pool_args, []}}, ledger: {Execution, []}],
    clients:
      for(
        {key, {fun, args}} <- calls,
        do: {key, {Pool, fun, [{:pid, :pool}, {:pid, :ledger} | args]}}
      ),
    clock: :quiet,
    expect_exit: if(name == :worker_death, do: [spawned2: :killed], else: []),
    invariants: [Laws.exclusive_execution({Execution, :active})],
    cover: [busy: {Execution, :busy}],
    finally: [{Execution, :idle} | for({key, _} <- calls, do: Laws.result_in(key, ok: :ok))],
    bounds: %{
      max_int: 5000,
      max_mailbox: 6,
      max_spawns: 3,
      max_stack: 30,
      max_call_timeouts: if(name == :timeout, do: 1, else: 0)
    },
    timeout: 45
  }

  result = Check.run(scenario)
  IO.puts(Check.format(result))

  if name == :stale do
    true =
      result.kind == :counterexample and
        result.property == "GlaPlus.Laws.Distributed.exclusive_execution/2"
  else
    true = result.kind == :pass and result.exhaustive
  end
end
