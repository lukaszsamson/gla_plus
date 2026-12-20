defmodule GlaPlus.Step153HordeTest do
  @moduledoc """
  Horde 0.10.0 reads the visible nodes again on every notification.
  The list sent for a nodedown can already include the peer again.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ThreeNodes, TwoNodes, Upstream}

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 180_000
  @file_name "test/fixtures/horde.ex"
  @both [cluster: :left, cluster: :right]
  @split {@both, [cluster: :left], @both}
  @back {@both, @both, @both}

  setup_all do
    ebin = Upstream.ex_ebin(:horde, ["lib/horde/cluster.ex", "lib/horde/node_listener.ex"])
    dir = Path.join(System.tmp_dir!(), "gla_horde_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@file_name])
    :ok = ThreeNodes.compile(dir, [])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, ebin: ebin, dir: dir}
  end

  defp model(name, ebin, scenario) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "horde_#{name}",
            files: [@file_name],
            ebin: [ebin],
            modules: [Horde.Cluster, Horde.NodeListener],
            bounds: %{max_spawns: 2},
            observe: {Fix.HordeClient, :result}
          },
          scenario
        )
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    r.terminals |> Enum.map(&TwoNodes.norm/1) |> Enum.uniq() |> Enum.sort()
  end

  defp check(fun, %{ebin: ebin, dir: dir}) do
    outcomes =
      model(fun, ebin, %{
        clients: [
          alice: {Fix.HordeClient, fun, [{:pid, :bob}]},
          bob: {Fix.HordeClient, :idle, [{:pid, :alice}]}
        ],
        nodes: [left: [:alice], right: [:bob]],
        keep_alive: [:alice, :bob]
      })

    for _ <- 1..3 do
      assert TwoNodes.run(dir, Fix.HordeClient, fun, :idle) in outcomes
    end

    outcomes
  end

  test "a sustained partition removes the peer and healing restores it", ctx do
    assert check(:partition, ctx) == [{{:ok, @split}, {:ok, :ok}}]
  end

  test "a quick reconnect can hide the interruption from membership updates", ctx do
    assert check(:reconnect, ctx) ==
             Enum.sort([{{:ok, @split}, {:ok, :ok}}, {{:ok, @back}, {:ok, :ok}}])
  end

  # control: a client that expects the update for the nodedown to be
  # without the peer fails in the run where the list has it again
  test "a client that expects the peer to be gone at the nodedown fails", %{ebin: ebin} do
    r =
      Check.run(%{
        name: "horde_strict",
        files: [@file_name],
        ebin: [ebin],
        modules: [Horde.Cluster, Horde.NodeListener],
        bounds: %{max_spawns: 2},
        observe: {Fix.HordeClient, :result},
        clients: [
          alice: {Fix.HordeClient, :reconnect_strict, [{:pid, :bob}]},
          bob: {Fix.HordeClient, :idle, [{:pid, :alice}]}
        ],
        nodes: [left: [:alice], right: [:bob]],
        keep_alive: [:alice, :bob]
      })

    assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
  end

  test "a cut between the other nodes changes the listener's own membership", %{
    ebin: ebin,
    dir: dir
  } do
    outcomes =
      model(:third, ebin, %{
        clients: [
          alice: {Fix.HordeClient, :observe_cut, [{:pid, :bob}, {:pid, :carol}]},
          bob: {Fix.HordeClient, :cut, [{:pid, :alice}, {:pid, :carol}]},
          carol: {Fix.HordeClient, :idle, [{:pid, :alice}, {:pid, :bob}]}
        ],
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        connect_all: true,
        keep_alive: [:alice, :bob, :carol]
      })

    initial = [cluster: :a, cluster: :b, cluster: :c]
    possible = [[cluster: :a], [cluster: :a, cluster: :b], [cluster: :a, cluster: :c]]
    assert outcomes == Enum.sort(for rows <- possible, do: {{:ok, {initial, rows}}, {:ok, true}})

    for _ <- 1..3 do
      assert {a, b, {:ok, :ok}} =
               ThreeNodes.run(dir, Fix.HordeClient, [:observe_cut, :cut, :idle],
                 connect_all: true
               )

      assert {a, b} in outcomes
    end
  end
end
