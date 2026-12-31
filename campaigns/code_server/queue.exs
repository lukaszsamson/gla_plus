alias Campaign.LoadQueue
alias GlaPlus.Check

# Expose the private entry points only on the campaign copy. The queue
# implementation is the running release's, including its tagged monitors.
out = Path.expand("_gla/code_server/otp_#{System.otp_release()}")
File.mkdir_p!(out)
file = Path.join(out, "gla_code_queue.erl")

source =
  Path.join(to_string(:code.lib_dir(:kernel)), "src/code_server.erl")
  |> File.read!()
  |> String.replace("-module(code_server).", """
  -module(gla_code_queue).
  -export([schedule_or_run_loader/4, run_loader/4, run_loader_next/2, schedule_on_load/4, on_load_down/3]).
  """)

File.write!(file, source)

{:ok, :gla_code_queue} =
  :compile.file(to_charlist(file), [:debug_info, :report_errors, outdir: to_charlist(out)])

ok = {:module, :gla_loader_sample}
failed = {:error, :on_load_failure}

for {mode, expected} <- [
      success: [{[ok, ok, ok], [], true}],
      retry: [{[failed, ok, ok], [:newer], true}],
      failure: [{[failed, failed, failed], [:newer, :older], false}],
      caller_down: [{[failed, ok, :killed], [:older], true}],
      loader_down: [{[failed, ok, ok], [:newer], true}],
      arrival: for(last <- [:late, :older], do: {[failed, ok, failed, ok], [:newer, last], true})
    ] do
  arg = if mode == :arrival, do: {:arrival, {:pid, :c3}}, else: mode

  clients = [
    driver: {LoadQueue, :drive, [{:pid, :c1}, arg]},
    c1: {LoadQueue, :waiter, [{:pid, :driver}]},
    c2: {LoadQueue, :waiter, [{:pid, :driver}]}
  ]

  clients =
    if mode == :arrival, do: clients ++ [c3: {LoadQueue, :late, [{:pid, :driver}]}], else: clients

  scenario = %{
    name: "code_queue_#{mode}",
    files: [Path.join(__DIR__, "queue.ex")],
    modules: [:gla_code_queue],
    ebin: [out],
    stubs: %{
      {:erlang, :call_on_load_function, 1} => {LoadQueue, :on_load},
      {:erlang, :module_loaded, 1} => {LoadQueue, :loaded},
      {:gla_code_queue, :get_object_code, 2} => {LoadQueue, :lookup},
      {:erts_code_purger, :finish_after_on_load, 2} => {LoadQueue, :purge}
    },
    clients: clients,
    keep_alive: Keyword.keys(clients),
    expect_exit:
      case mode do
        :caller_down -> [c1: :killed, c2: :killed]
        :loader_down -> [spawned1: :killed]
        _ -> []
      end,
    finally:
      [GlaPlus.Laws.waiters_released({LoadQueue, :waiters}, {LoadQueue, :outcomes})] ++
        if(mode == :caller_down,
          do: [{LoadQueue, :survivors_quiet}],
          else: [GlaPlus.Laws.quiescent_mailboxes(Keyword.keys(clients))]
        ),
    observe: {LoadQueue, :observed},
    bounds: %{max_int: 5000, max_mailbox: 6, max_stack: 30},
    timeout: 20
  }

  result = Check.run(scenario)
  IO.puts(Check.format(result))
  true = result.kind == :pass and result.exhaustive
  ends = for order <- [:a_first, :b_first], outcome <- expected, do: {order, outcome}
  true = Enum.sort(ends) == Enum.sort(result.terminals)

  if mode in [:retry, :arrival] do
    control =
      Check.run(%{
        scenario
        | name: "code_queue_#{mode}_fifo",
          finally: [{LoadQueue, :oldest_first}]
      })

    true =
      control.kind == :counterexample and control.property == "Campaign.LoadQueue.oldest_first/1"

    IO.puts("#{mode}: FIFO retry order refuted")
  end
end
