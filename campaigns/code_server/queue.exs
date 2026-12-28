alias Campaign.LoadQueue
alias GlaPlus.Check

ok = {:module, :gla_loader_sample}
failed = {:error, :on_load_failure}

for {mode, outcomes, expected} <- [
      {:success, [:ok], {[ok, ok, ok], [], true}},
      {:retry, [:fail, :ok], {[failed, ok, ok], [:newer], true}},
      {:failure, [:fail, :fail, :fail], {[failed, failed, failed], [:newer, :older], false}}
    ] do
  scenario = %{
    name: "code_queue_#{mode}",
    files: [Path.join(__DIR__, "queue.ex")],
    modules: [:code_server],
    stubs: %{
      {:erlang, :module_loaded, 1} => {LoadQueue, :loaded},
      {:code_server, :get_object_code, 2} => {LoadQueue, :lookup},
      {:erts_code_purger, :finish_after_on_load, 2} => {LoadQueue, :purge}
    },
    clients: [
      driver: {LoadQueue, :drive, [{:pid, :c1}, outcomes]},
      c1: {LoadQueue, :waiter, [{:pid, :driver}]},
      c2: {LoadQueue, :waiter, [{:pid, :driver}]}
    ],
    keep_alive: [:driver, :c1, :c2],
    finally: [],
    observe: {LoadQueue, :observed},
    bounds: %{max_int: 5000, max_mailbox: 6, max_stack: 30},
    timeout: 20
  }

  result = Check.run(scenario)
  IO.puts(Check.format(result))
  true = result.kind == :pass and result.exhaustive
  [a_first: ^expected, b_first: ^expected] = Enum.sort(result.terminals)

  if mode == :retry do
    control =
      Check.run(%{scenario | name: "code_queue_fifo", finally: [{LoadQueue, :oldest_first}]})

    true =
      control.kind == :counterexample and control.property == "Campaign.LoadQueue.oldest_first/1"

    IO.puts("FIFO retry order refuted")
  end
end
