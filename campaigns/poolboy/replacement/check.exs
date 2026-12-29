alias Replacement.Loans
alias GlaPlus.{Check, Laws}
{{file, ebin, args}, _} = Code.eval_file(Path.join(__DIR__, "setup.exs"))

base = %{
  files: [file],
  modules: [:poolboy, :poolboy_sup],
  ebin: [ebin],
  servers: [pool: {:poolboy, {args, []}}],
  clock: :quiet,
  cover: [queued: {Loans, :queued}],
  bounds: %{max_int: 5000, max_mailbox: 6, max_spawns: 4, max_stack: 30},
  timeout: 90
}

verify = fn scenario ->
  result = Check.run(scenario)
  IO.puts("#{scenario.name}\n" <> Check.format(result))
  true = result.kind == :pass and result.exhaustive
  [%{name: :queued, status: :reached}] = result.cover
  result
end

for {which, victim} <- [regular: :spawned2, overflow: :spawned3] do
  verify.(
    Map.merge(base, %{
      name: "poolboy_replace_#{which}",
      clients: [
        holder: {Loans, :holder, [{:pid, :pool}, {:pid, :waiter}, which]},
        waiter: {Loans, :waiter, [{:pid, :pool}]}
      ],
      expect_exit: [{victim, :killed}],
      finally: [
        Laws.result_in(:holder, ok: :recovered),
        Laws.result_in(:waiter, ok: :served)
      ]
    })
  )
end

# If EXIT reaches the pool before checkin, the pool may need to create
# a worker both to service the waiter and to refill overflow afterwards.
race =
  Map.merge(base, %{
    name: "poolboy_return_race",
    clients: [
      holder: {Loans, :race, [{:pid, :pool}, {:pid, :waiter}]},
      waiter: {Loans, :observe, [{:pid, :pool}]}
    ],
    async_signals: :all,
    expect_exit: [spawned2: :killed],
    finally: [Laws.result_in(:waiter, ok: :returned)],
    observe: {Loans, :observed},
    bounds: %{base.bounds | max_spawns: 5}
  })

result = verify.(race)
[ok: :alive, ok: :dead, ok: :fresh] = Enum.sort(result.terminals)

# Even synchronous signals do not guarantee liveness on first inspection.
negative =
  Check.run(%{
    race
    | name: "poolboy_return_live",
      async_signals: false,
      finally: [{Loans, :live}]
  })

unless negative.kind == :counterexample and negative.property == "Replacement.Loans.live/1" and
         {:ok, :dead} in negative.terminals,
       do: raise(Check.format(negative))

IO.inspect(negative.terminals, label: "Expected counterexample to #{negative.property}")
