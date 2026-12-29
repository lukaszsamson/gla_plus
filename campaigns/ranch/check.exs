alias Campaign.RanchSlot
alias GlaPlus.{Check, Laws}
[src] = System.argv()
ebin = Path.expand("_gla/ranch-ebin")
File.mkdir_p!(ebin)
source = Path.join(src, "src/ranch_conns_sup.erl")

{:ok, :ranch_conns_sup} =
  :compile.file(to_charlist(source), [:debug_info, {:outdir, to_charlist(ebin)}])

true = Code.prepend_path(ebin)
file = Path.join(__DIR__, "client.ex")
Code.require_file(file)

for {mode, expected} <- [close: {0, 1}, remove: {0, 0}] do
  ^expected = Task.await(Task.async(fn -> RanchSlot.run(mode) end), 15_000)
  IO.inspect(expected, label: "BEAM #{mode}")

  scenario = %{
    name: "ranch_#{mode}",
    files: [file],
    ebin: [ebin],
    modules: [:ranch_conns_sup],
    clients: [driver: {RanchSlot, :run, [mode]}],
    keep_alive: [:driver],
    expect_exit: [spawned1: :killed],
    checks: [:no_leftover_processes, :no_leftover_monitors, :no_stray_messages],
    observe: {RanchSlot, :observed},
    finally: [Laws.result_in(:driver, ok: expected)],
    bounds: %{max_int: 5000, max_stack: 30, max_spawns: 2, max_mailbox: 5},
    timeout: 90
  }

  r = Check.run(scenario)
  IO.puts(Check.format(r))
  true = r.kind == :pass and r.exhaustive
  [^expected] = r.terminals

  if mode == :remove do
    control = Check.run(%{scenario | name: "ranch_removed_exit", finally: [{RanchSlot, :exited}]})
    IO.puts(Check.format(control))
    :counterexample = control.kind
    "Campaign.RanchSlot.exited/1" = control.property
    [^expected] = control.terminals
  end
end
