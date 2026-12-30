Code.require_file("fixtures/step216.ex", __DIR__)

defmodule GlaPlus.Step216LawsTest do
  # Laws and checks that said the wrong thing (reviews of 90c1491), each with a
  # program that is wrong and one that is not.
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws}
  alias Fix.Step216.{Leaves, Noisy, Owner, Pool}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000
  @fixture "test/fixtures/step216.ex"

  defp run(name, opts),
    do: Check.run(Map.merge(%{name: "step216_#{name}", files: [@fixture]}, Map.new(opts)))

  defp passes(r), do: assert(r.kind == :pass and r.exhaustive, Check.format(r))

  defp fails(r, property) do
    assert {r.kind, r.property} == {:counterexample, property}, Check.format(r)
    r.reason
  end

  describe "a check that asks `last`, which is not in the VIEW" do
    defp noisy(how, opts),
      do: run("noisy_#{how}", [servers: [srv: {Noisy, how}]] ++ opts)

    test "no_unexpected_messages: the run that ends in the state of another run" do
      check = [checks: [:no_unexpected_messages]]
      fails(noisy(:chosen, check), "no_unexpected_messages")
      fails(noisy(:always, check), "no_unexpected_messages")
      r = noisy(:never, check)
      passes(r)
      assert r.stats.distinct == noisy(:never, []).stats.distinct
    end

    test "... beside a law of operations, which has a view of its own" do
      opts = [checks: [:no_unexpected_messages], invariants: [Laws.resources_released()]]
      fails(noisy(:chosen, opts), "no_unexpected_messages")
    end

    test "an invariant of the scenario's own TLA+" do
      own = [props: "test/fixtures/step216_props.tla", invariants: ["Step216NoDefault"]]
      fails(noisy(:chosen, own), "Step216NoDefault")
      passes(noisy(:never, own))
    end
  end

  describe "no_orphan_workers: an owner that is dead owns nobody" do
    @law Laws.no_orphan_workers({Pool, :children}, nil: :pool)
    @orphans "GlaPlus.Laws.Distributed.no_orphan_workers/6"

    defp pool(name, how, client, opts) do
      run(
        "pool_#{name}",
        [
          servers: [pool: {Pool, how}],
          clients: [alice: {Pool, client, [{:pid, :pool}]}],
          expect_exit: if(client == :kills, do: [pool: :killed], else: [])
        ] ++ opts
      )
    end

    test "a pool that is killed, or stops, and leaves its worker" do
      dead = [cover: [dead: {Pool, :dead_owner}], finally: [@law]]
      assert fails(pool("killed", :plain, :kills, dead), @orphans) =~ "no owner has it as a child"
      assert fails(pool("stopped", :plain, :stops, dead), @orphans) =~ "no owner has it"
      assert Pool.real(:plain, :kills) == {false, true}
      assert Pool.real(:plain, :stops) == {false, true}
    end

    test "one that stops its worker in terminate/2, or is linked to it" do
      for how <- [:stops, :linked, :trapping] do
        ran = [cover: [ran: Laws.covers_workers({Pool, :children}, nil: :pool)]]
        # (:invariants also while the worker is told of the end)
        passes(pool("#{how}_end", how, :stops, [finally: [@law]] ++ ran))
        passes(pool("#{how}_all", how, :stops, [invariants: [@law]] ++ ran))
        assert Pool.real(how, :stops) == {false, false}
      end
    end

    test "covers_workers: the living child of a dead owner is none" do
      cover = [cover_finally: [one: Laws.covers_workers({Pool, :children}, nil: :pool)]]
      r = pool("cover", :plain, :kills, cover)
      assert r.kind == :not_covered, Check.format(r)
    end
  end

  describe "no_stale_routing" do
    defp route(again?) do
      run("route_#{again?}",
        servers: [srv: {Owner, 0}],
        clients: [
          boss: {Owner, :boss, [{:pid, :srv}, {:pid, :bob}, again?]},
          bob: {Owner, :bob, [{:pid, :srv}]}
        ],
        invariants: [Laws.no_stale_routing({Owner, :owners}, operations: [:ask])],
        cover: [asked: Laws.covers_operation(:ask)]
      )
    end

    test "an owner that has its key again is no old one" do
      passes(route(true))
      assert fails(route(false), "GlaPlus.Operation.routed/4") =~ "srv was no longer the owner"
    end
  end

  describe "resources_released: messages" do
    @released "GlaPlus.Operation.released/4"

    defp leaves(fun, args, opts \\ []) do
      run(
        "leaves_#{fun}_#{Enum.join(args, "_")}",
        [
          clients: [alice: {Leaves, fun, args}],
          keep_alive: [:alice],
          finally: [Laws.resources_released()],
          cover: [over: Laws.covers_operation(:run)]
        ] ++ opts
      )
    end

    test "a timer's message is taken, and an equal one is there" do
      passes(leaves(:taken, [], cover_finally: [equal: {Leaves, :message?}]))
      assert fails(leaves(:left, []), @released) =~ ~r/left the message :later .*its timer/
    end

    test "of two equal timers the operation's is the one that counts" do
      quiet = [clock: :quiet, bounds: %{max_int: 100}]

      passes(
        leaves(:two_timers, [20, 10], quiet ++ [cover_finally: [equal: {Leaves, :message?}]])
      )

      reason = fails(leaves(:two_timers, [5, 10], quiet), @released)

      # (it is the second :tick that is left, and the step is that one's)
      r = leaves(:two_timers, [5, 10], quiet)
      [_, second] = for %{text: t, n: n} <- r.trace, t =~ "receives :tick", t =~ "timer", do: n
      assert reason =~ "arrived in step #{second - 1}"
    end

    test "a reference in the value of a reply, and in what a function has kept" do
      for fun <- [:reply, :closure] do
        assert fails(leaves(fun, [false]), @released) =~ "left the message"
        passes(leaves(fun, [true]))
      end
    end
  end

  test "a property of the scenario may have the name of a law" do
    for kind <- [:invariants, :finally],
        do:
          passes(
            run("name_#{kind}", [
              {kind, [{Leaves, :no_orphan_workers}]} | [servers: [srv: {Noisy, :never}]]
            ])
          )
  end
end
