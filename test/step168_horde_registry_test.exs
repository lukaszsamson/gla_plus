defmodule GlaPlus.Step168HordeRegistryTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Upstream}
  alias Fix.HordeRegistry, as: Client

  @moduletag :capture_log
  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 240_000

  @fixture "test/fixtures/horde_registry.ex"

  test "registration and removal update the tables and the CRDT" do
    ebin =
      Upstream.ex_ebin(:horde, [
        "lib/horde/registry.ex",
        "lib/horde/registry_impl.ex",
        "lib/horde/table_utils.ex"
      ])

    r =
      Check.run(%{
        name: "horde_registry",
        files: [@fixture],
        ebin: [ebin],
        modules: [
          Supervisor.Default,
          Horde.Registry,
          Horde.RegistryImpl,
          Horde.RegistryImpl.State,
          Horde.TableUtils,
          DeltaCrdt,
          DeltaCrdt.AWLWWMap,
          DeltaCrdt.AWLWWMap.Dots,
          DeltaCrdt.CausalCrdt
        ],
        clients: [alice: {Client, :run, []}],
        keep_alive: [:alice],
        shared_ets: true,
        bounds: %{max_int: 1_000_000_000, max_stack: 48, max_spawns: 3},
        observe: {Client, :result},
        stubs: %{
          {:rand, :uniform, 1} => {Client, :id},
          {System, :monotonic_time, 1} => {Client, :time},
          {:erlang, :monotonic_time, 1} => {Client, :time},
          {:telemetry, :execute, 3} => {Client, :ignore},
          {Process, :send_after, 3} => {Client, :ignore},
          {:erlang, :send_after, 3} => {Client, :ignore},
          {MerkleMap, :update_hashes, 1} => {Client, :identity},
          {MerkleMap, :prepare_partial_diff, 2} => {Client, :prepare},
          {MerkleMap, :continue_partial_diff, 3} => {Client, :diff},
          {MerkleMap, :put, 3} => {Client, :put},
          {MerkleMap, :delete, 2} => {Client, :delete}
        }
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)

    assert Enum.sort(r.terminals) == [
             {:ok, {false, true, :first, [], nil}},
             {:ok, {true, true, :first, [], nil}}
           ]

    # Sample both scheduling points without requiring a race on every VM.
    assert {:ok, apply(Client, :run, [])} in r.terminals

    for key <- 1..50 do
      assert {:ok, apply(Client, :round_trip, [key])} in r.terminals
    end
  end
end
