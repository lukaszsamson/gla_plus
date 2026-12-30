defmodule GlaPlus.EtsClaimTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias Fix.EtsClaim, as: Fix
  @moduletag :tlc
  @moduletag :full
  @file_ "test/fixtures/ets_claim.ex"
  @compile {:no_warn_undefined, [Fix]}

  setup_all do
    Loader.compile_file(@file_)
    :ok
  end

  defp outcomes(owner, args, contender, shared) do
    r =
      Check.run(
        %{
          name: "claim_#{contender}_#{shared}",
          files: [@file_],
          clients: [alice: {Fix, owner, args}, bob: {Fix, contender, []}],
          keep_alive: [:alice, :bob],
          shared_ets: shared,
          checks: [:one_outcome]
        },
        one_outcome_trace: false
      )

    assert {r.kind, r.property} == {:counterexample, "one_outcome"}, Check.format(r)
    for %{alice: {:ok, a}, bob: {:ok, b}} <- r.terminals, into: MapSet.new(), do: {a, b}
  end

  test "a second claim can succeed after a name clash even for private tables" do
    # Hold the name across the first attempt only on the BEAM.
    :new = Fix.claim()
    parent = self()

    task =
      Task.async(fn ->
        first = Fix.claim()
        send(parent, :tried)
        receive do: (:go -> {first, Fix.claim()})
      end)

    assert_receive :tried, 5_000
    assert Fix.release()
    send(task.pid, :go)
    assert Task.await(task) == {:taken, :new}

    expected =
      MapSet.new([{true, {:taken, :new}}, {true, {:taken, :taken}}, {true, {:new, :taken}}])

    for shared <- [false, true] do
      assert outcomes(:owner, [{:pid, :bob}], :retry, shared) == expected
    end
  end

  test "a competitor can claim the name between deletion and recreation" do
    expected = MapSet.new([{:new, :taken}, {:taken, :new}])

    for shared <- [false, true] do
      assert outcomes(:reclaim, [{:pid, :bob}], :compete, shared) == expected
    end
  end

  test "another claim can see a table created and deleted in consecutive calls" do
    expected = MapSet.new([{false, :new}, {true, :taken}, {true, :new}])

    for shared <- [false, true] do
      assert outcomes(:briefly, [], :claim, shared) == expected
    end
  end
end
