alias Campaign.Deadlines
alias GlaPlus.{Check, TwoNodes}

file = Path.join(__DIR__, "calls.ex")

dir =
  Path.join(
    System.tmp_dir!(),
    "gla_deadlines_#{System.pid()}_#{System.unique_integer([:positive])}"
  )

partial = {{[left: :early], [:right]}, {[right: :committed, left: :local], []}, :empty}
expired = {:timeout, :abandoned, :empty}

cases = [
  retry: {[:request, :request], :empty},
  dedup: {[:request], :empty},
  multi: partial,
  wait: {:no_response, :answer, :empty},
  abandon: expired,
  absolute: expired,
  batch: {[error: {:erpc, :timeout}, ok: :local], :empty}
]

try do
  :ok = TwoNodes.compile(dir, [file])

  for {mode, expected} <- cases, System.argv() == [] or Atom.to_string(mode) in System.argv() do
    other =
      case mode do
        :multi -> :serve
        m when m in [:retry, :dedup] -> :ledger
        _ -> :idle
      end

    actual = TwoNodes.run(dir, Deadlines, mode, other)
    IO.inspect(actual, label: "BEAM #{mode}")
    {{:ok, ^expected}, {:ok, :ok}} = actual

    scenario = %{
      name: "deadline_#{mode}",
      files: [file],
      nodes: [left: [:alice], right: [:bob]],
      clients: [
        alice: {Deadlines, mode, [{:pid, :bob}]},
        bob: {Deadlines, other, [{:pid, :alice}]}
      ],
      keep_alive: [:alice, :bob],
      clock: :quiet,
      checks: [:no_stray_messages, :no_leftover_monitors, :no_leftover_timers],
      finally: [{Deadlines, :correct, [expected]}],
      bounds: %{max_int: 1000, max_spawns: 4, max_timer_fires: 2},
      timeout: 90
    }

    r = Check.run(scenario)
    IO.puts(Check.format(r))

    if mode == :absolute do
      true = r.kind == :unsupported and r.reason =~ "absolute timeout"
    else
      true = r.kind == :pass and r.exhaustive
    end

    if mode == :retry do
      broken = Check.run(%{scenario | finally: [{Deadlines, :once}]})
      IO.puts(Check.format(broken))
      true = broken.kind == :counterexample and broken.property == "Campaign.Deadlines.once/1"
    end

    if mode == :multi do
      broken = Check.run(%{scenario | finally: [{Deadlines, :no_commit}]})
      IO.puts(Check.format(broken))

      true =
        broken.kind == :counterexample and broken.property == "Campaign.Deadlines.no_commit/1"
    end
  end
after
  File.rm_rf!(dir)
end
