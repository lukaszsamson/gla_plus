alias Campaign.{Dispatch, Signals}

Code.require_file("dispatch.ex", __DIR__)
Code.require_file("../signals.ex", __DIR__)

modes =
  case System.argv() do
    [] -> [false, true]
    ["serial"] -> [false]
    ["parallel"] -> [true]
    _ -> raise "expected serial or parallel"
  end

for parallel <- modes, from <- [1, 0], to <- [0, 1] do
  outcomes = Dispatch.expected(from, to, parallel)

  scenario = %{
    name: "dispatch_#{from}_#{to}_#{parallel}",
    files: [Path.join(__DIR__, "dispatch.ex")],
    registry: :source,
    shared_ets: true,
    stubs: %{{:erlang, :phash2, 2} => {Dispatch, :bucket}},
    clients: [c1: {Dispatch, :run, [from, to, parallel]}],
    keep_alive: [:c1],
    clock: :quiet,
    finally: [{Dispatch, :allowed, [outcomes]}],
    cover_finally: for({key, value} <- outcomes, do: {key, {Dispatch, :seen, [value]}}),
    bounds: %{max_int: 5000, max_stack: 30, max_spawns: 7, max_mailbox: 8},
    timeout: 90
  }

  Signals.check(scenario, :pass)

  if not parallel and from == 1 and to == 0 do
    # A single snapshot could not contain both registrations.
    Signals.check(
      %{
        scenario
        | name: "dispatch_snapshot",
          finally: [{Dispatch, :seen, [[:old]]}],
          cover_finally: []
      },
      "Campaign.Dispatch.seen/2"
    )
  end
end
