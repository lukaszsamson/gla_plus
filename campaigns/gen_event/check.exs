alias Campaign.Event
alias GlaPlus.Check

file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

received = {:ok, [:new, :seed], [:swapped, :deleted]}
absent = {:error, :module_not_found}

for {mode, notify_first, swap_first} <- [
      {:replace, {:ok, [:old, :seed], [:swapped, :deleted]}, received},
      {:reject, {{:error, {:error, [:old, :seed]}}, absent, [:swapped]},
       {{:error, {:error, [:seed]}}, absent, [:swapped]}},
      {:remove, {:ok, [:missing], [:removed]}, received},
      {:supervise, {:ok, [:missing], [:removed, :deleted]}, received}
    ] do
  for {order, expected} <- [notify_first: notify_first, swap_first: swap_first] do
    actual = Task.await(Task.async(fn -> Event.run(mode, order) end))
    IO.inspect(actual, label: "BEAM #{mode} #{order}")
    ^expected = actual
  end

  actual = Task.await(Task.async(fn -> Event.run(mode, :race) end))
  true = actual in [notify_first, swap_first]

  scenario = %{
    name: "gen_event_#{mode}",
    files: [file],
    modules: [:gen_event],
    stubs: %{
      {:proc_lib, :start_link, 5} => {Event, :start},
      {:proc_lib, :init_ack, 2} => {Event, :ack}
    },
    clients: [c1: {Event, :run, [mode, :race]}],
    keep_alive: [:c1],
    observe: {Event, :observed},
    finally: [GlaPlus.Laws.result_in(:c1, ok: notify_first, ok: swap_first)],
    bounds: %{max_int: 5000, max_mailbox: 6, max_spawns: 2, max_stack: 30},
    timeout: 30
  }

  result = Check.run(scenario)
  IO.puts(Check.format(result))
  true = result.kind == :pass and result.exhaustive
  true = Enum.sort([notify_first, swap_first]) == Enum.sort(result.terminals)

  if mode == :remove do
    control = Check.run(%{scenario | name: "gen_event_inherit", finally: [{Event, :supervised}]})
    true = control.kind == :counterexample and control.property == "Campaign.Event.supervised/1"
    true = notify_first in control.terminals
    IO.puts("Replacement without inherited supervision reproduced")
  end
end
