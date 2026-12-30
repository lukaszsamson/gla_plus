defmodule GlaPlus.ErpcDeadlinesTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 180_000
  @fixture "test/fixtures/erpc_deadlines.ex"

  setup_all do
    dir =
      Path.join(
        System.tmp_dir!(),
        "gla_erpc_deadlines_#{System.pid()}_#{System.unique_integer([:positive])}"
      )

    :ok = TwoNodes.compile(dir, [@fixture])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp scenario(fun) do
    %{
      name: "erpc_deadlines_#{fun}",
      files: [@fixture],
      nodes: [left: [:alice], right: [:bob]],
      clients: [
        alice: {Fix.ErpcDeadlines, fun, [{:pid, :bob}]},
        bob: {Fix.ErpcDeadlines, :idle, [{:pid, :alice}]}
      ],
      keep_alive: [:alice, :bob],
      checks: [:one_outcome, :no_stray_messages, :no_leftover_monitors],
      bounds: %{min_int: -1000, max_int: 1000, max_spawns: 2},
      clock: :quiet
    }
  end

  test "a literal deadline is not a time on the model clock", %{dir: dir} do
    assert RealRuns.two(dir, Fix.ErpcDeadlines, :literal, :idle) == {{:ok, :badarg}, {:ok, :ok}}
    refused(scenario(:literal))
  end

  @tag :full
  test "a deadline sent from another VM or made by a stub" do
    s = scenario(:from_peer)

    refused(%{
      s
      | clients: Keyword.put(s.clients, :bob, {Fix.ErpcDeadlines, :sender, [{:pid, :alice}]})
    })

    for stub <- [:ahead, :behind] do
      refused(
        Map.put(scenario(:relative_to_clock), :stubs, %{
          {System, :monotonic_time, 1} => {Fix.ErpcDeadlines, stub}
        })
      )
    end
  end

  @tag :full
  test "request, collection and multicall all refuse absolute deadlines" do
    for op <- [:wait, :collection, :multicall], do: refused(scenario(op))
  end

  @tag :full
  test "malformed timeout arguments are still badarg", %{dir: dir} do
    r = Check.run(scenario(:invalid))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    expected = {:ok, List.duplicate(:badarg, 4)}
    assert [%{alice: ^expected}] = r.terminals
    assert RealRuns.two(dir, Fix.ErpcDeadlines, :invalid, :idle) == {expected, {:ok, :ok}}
  end

  defp refused(s) do
    r = Check.run(s)
    assert r.kind == :unsupported and r.reason =~ "absolute timeout", Check.format(r)
  end
end
