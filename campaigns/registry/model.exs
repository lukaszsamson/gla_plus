alias Campaign.Entries
file = Path.join(__DIR__, "entries.ex")

for {mode, law, ends} <- [
      {:dispatch, {Entries, :dispatch}, [late: :late, empty: :empty]},
      {:duplicates, {Entries, :seen, [{[:a, :b], [:a, :b]}]}, []},
      {:reclaim, {Entries, :seen, [[]]}, []},
      {:replace, {Entries, :seen, [:undefined]}, []}
    ],
    System.argv() == [] or Atom.to_string(mode) in System.argv() do
  scenario = %{
    name: "registry_#{mode}",
    files: [file],
    registry: :source,
    shared_ets: true,
    clients: [c1: {Entries, :run, [mode]}],
    keep_alive: [:c1],
    clock: :quiet,
    expect_exit: if(mode in [:replace, :reclaim], do: [spawned3: :killed], else: []),
    finally: [law],
    cover_finally: for({key, value} <- ends, do: {key, {Entries, :seen, [value]}}),
    bounds: %{max_int: 5000, max_stack: 30, max_spawns: 7, max_mailbox: 8},
    timeout: 90
  }

  result = GlaPlus.Check.run(scenario)
  IO.puts(GlaPlus.Check.format(result))
  true = result.kind == :pass and result.exhaustive

  if mode == :dispatch do
    result = GlaPlus.Check.run(%{scenario | finally: [{Entries, :fresh}], cover_finally: []})
    IO.puts(GlaPlus.Check.format(result))
    true = result.kind == :counterexample and result.property == "Campaign.Entries.fresh/1"
  end
end
