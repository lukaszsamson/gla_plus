defmodule GlaPlus.Step180RacingLawsTest do
  @moduledoc """
  Step 180: laws on programs whose fault needs an interleaving.

  Seven programs under `examples/`, each with two scenario files that
  differ in the program and in nothing else. The original has a
  counterexample of the law; the repair passes exhaustively. The third
  check of each case is the original program without the race: the
  other party left out, or its steps after the first party's. It passes
  exhaustively, so the fault is not in any one process's own steps.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, Scenario}

  @moduletag :tlc
  @moduletag :full
  @moduletag :capture_log
  @moduletag timeout: 300_000

  defp check(scenario) do
    r = Check.run(scenario)

    if System.get_env("GLA_STEP180_PRINT") do
      IO.puts(
        "#{scenario.name}: #{r.kind} #{r.property}, #{length(r.trace)} steps, " <>
          "#{inspect(r.stats)}, cover #{inspect(r.cover)}"
      )

      if r.kind == :counterexample, do: IO.puts(Check.format(r))
    end

    r
  end

  defp passes(r), do: assert(r.kind == :pass and r.exhaustive, Check.format(r))

  # `program` is the keys in which the two files may differ
  defp original_and_repair(dir, original, repair, program, law) do
    original = Scenario.load("examples/#{dir}/#{original}.exs")
    repair = Scenario.load("examples/#{dir}/#{repair}.exs")
    same = &Map.drop(Map.from_struct(&1), [:name, program])
    assert same.(original) == same.(repair)
    assert names(original, program) == names(repair, program)

    r = check(original)
    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "GlaPlus.Laws.Distributed." <> law, Check.format(r)

    # (the entries of cover: and cover_finally: were reached: the repair
    # was put to the situation the original fails in)
    passes(check(repair))
    original
  end

  defp names(scenario, key), do: Keyword.keys(Map.fetch!(scenario, key))

  # the original without the race; what the race leads to is not reached
  defp without_race(scenario, changes) do
    changes = Map.merge(%{cover: [], cover_finally: []}, Map.new(changes))
    passes(check(Map.merge(%{scenario | name: scenario.name <> "_alone"}, changes)))
  end

  test "a retry beside a late reply: at_most_once_per_request" do
    s =
      original_and_repair(
        "late_reply",
        "charged_twice",
        "charged_once",
        :servers,
        "at_most_once_per_request/3"
      )

    # a buyer alone is answered in time, with the same shop and times
    without_race(s, clients: Keyword.take(s.clients, [:alice]))
  end

  test "a late duplicate reply: quiescent_mailboxes" do
    s =
      original_and_repair(
        "stale_answer",
        "left_in_mailbox",
        "nothing_left",
        :clients,
        "quiescent_mailboxes/2"
      )

    without_race(s,
      clients: Keyword.take(s.clients, [:alice]),
      keep_alive: [:alice],
      finally: [Laws.quiescent_mailboxes([:alice])]
    )
  end

  test "two publishers and one demand: demand_respected" do
    s =
      original_and_repair(
        "shared_demand",
        "over_demand",
        "within_demand",
        :clients,
        "demand_respected/2"
      )

    # each of the two alone keeps to the demand
    for name <- [:pubA, :pubB], do: without_race(s, clients: Keyword.take(s.clients, [name]))
  end

  test "a cancellation against a dispatch: no_events_after_cancel" do
    s =
      original_and_repair(
        "cancel",
        "event_after_cancel",
        "cancel_is_last",
        :servers,
        "no_events_after_cancel/2"
      )

    # the event has been sent when the subscription is cancelled
    args = [{:pid, :feed}, {:pid, :reader}, :e1]

    without_race(s,
      clients: [publisher: {Example.FeedClients, :publish_then_cancel, args}],
      cover_finally: [{Example.FeedLaws, :event_then_cancel}]
    )
  end

  test "a read on a replica that lags: read_your_writes" do
    s =
      original_and_repair("replica", "stale_read", "own_read", :clients, "read_your_writes/2")

    # the write is on its way to the replica before the read is
    args = [{:pid, :primary}, {:pid, :replica}]
    without_race(s, clients: [alice: {Example.Session, :write_wait_and_read, args}])
  end

  test "a stale owner after a transfer: fenced_writes" do
    s =
      original_and_repair("transfer", "stale_owner", "fenced_owner", :servers, "fenced_writes/2")

    # nobody takes the lease over; it is taken over before the owner asks
    without_race(s, clients: Keyword.take(s.clients, [:alice]))

    args = [{:pid, :lease}, {:pid, :store}]
    without_race(s, clients: [bob: {Example.Owner, :take_over_then_write, args}])
  end

  test "a stop against a pending job: clean_handoff" do
    s =
      original_and_repair("shutdown", "lost_job", "handed_on", :servers, "clean_handoff/4")

    # the worker is stopped when it has done what it accepted
    args = [{:pid, :worker}, [:j1, :j2]]
    without_race(s, clients: [client: {Example.WorkerClients, :submit_then_stop, args}])
  end
end
