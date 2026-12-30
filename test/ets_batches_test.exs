defmodule GlaPlus.EtsBatchesTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias Fix.EtsBatches, as: Fix
  @moduletag :tlc
  @moduletag :full
  @file_ "test/fixtures/ets_batches.ex"
  @compile {:no_warn_undefined, [Fix]}

  setup_all do
    Loader.compile_file(@file_)
    :ok
  end

  test "only scans matching a key in the last bucket finish immediately" do
    expected = MapSet.new(for a <- [false, true], b <- [false, true], do: {a or b, a, b})

    # Use two distinct keys for each placement, including a collision.
    {last, other} =
      Enum.reduce_while(1..4096, {[], []}, fn k, {last, other} ->
        {_, hit, _} = Fix.overlap(k, k + 1)
        last = if hit and length(last) < 2, do: [k | last], else: last
        other = if not hit and length(other) < 2, do: [k | other], else: other

        if length(last) == 2 and length(other) == 2,
          do: {:halt, {last, other}},
          else: {:cont, {last, other}}
      end)

    keys = last ++ other
    assert MapSet.new(for a <- keys, b <- keys, a != b, do: Fix.overlap(a, b)) == expected
    assert outcomes(:overlap, [1, 2], :overlap) == expected
  end

  test "readers of a shared table agree even when the non-owner scans first" do
    r =
      Check.run(%{
        name: "ets_batches_shared",
        files: [@file_],
        clients: [alice: {Fix, :owner, [{:pid, :bob}, 1]}, bob: {Fix, :reader, []}],
        shared_ets: true,
        checks: [:one_outcome]
      })

    assert {r.kind, r.property} == {:counterexample, "one_outcome"}, Check.format(r)

    assert MapSet.new(r.terminals, &{&1.alice, &1.bob}) ==
             MapSet.new([{{:ok, true}, {:ok, true}}, {{:ok, false}, {:ok, false}}])
  end

  for type <- [:set, :bag, :duplicate_bag] do
    test "a full last batch in a #{type} can end immediately or with a continuation" do
      type = unquote(type)
      expected = MapSet.new([{true, true}, {false, false}])

      # Find both bucket placements on this VM, independently of atom hashes.
      real =
        Enum.reduce_while(1..4096, MapSet.new(), fn key, seen ->
          seen = MapSet.put(seen, Fix.scan(type, key))
          if seen == expected, do: {:halt, seen}, else: {:cont, seen}
        end)

      assert real == expected

      assert outcomes(:scan, [type, 1], type) == expected
    end
  end

  defp outcomes(fun, args, suffix) do
    r =
      Check.run(
        %{
          name: "ets_batches_#{suffix}",
          files: [@file_],
          clients: [alice: {Fix, fun, args}],
          checks: [:one_outcome]
        },
        one_outcome_trace: false
      )

    assert {r.kind, r.property} == {:counterexample, "one_outcome"}, Check.format(r)
    MapSet.new(r.terminals, &elem(&1.alice, 1))
  end
end
