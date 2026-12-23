defmodule GlaPlus.Step91NodeNewsTest do
  @moduledoc """
  `:net_kernel.monitor_nodes/1` and `:global.trans/2..4` on two nodes,
  in the model and on two real nodes (`GlaPlus.TwoNodes`); what the
  nodes show has to be one of the model's outcomes.

    * a subscriber is told `{:nodedown, node}` and `{:nodeup, node}`,
      on the side that disconnects as on the other; a process that did
      not subscribe is told nothing;
    * a transaction is the lock, the function and the lock given back,
      also when the function raises; one that does not get the lock is
      `:aborted`.

  `monitor_nodes/2` with options other than `node_type` and a second
  subscription of one process stop the check.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 900_000
  @trials 4

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_node_news_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, ["test/fixtures/node_news.ex"])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp model(name, left, right) do
    r =
      Check.run(%{
        name: "node_news_" <> name,
        files: ["test/fixtures/node_news.ex"],
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.NodeNews, left, [{:pid, :bob}]},
          bob: {Fix.NodeNews, right, [{:pid, :alice}]}
        ],
        keep_alive: [:alice, :bob],
        checks: [:one_outcome]
      })

    assert r.kind == :pass or {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob})
  end

  defp expect(nil, _outcomes), do: :ok
  defp expect(expected, outcomes), do: assert(outcomes == expected)

  for {name, left, right, expected} <- [
        {"told", :breaker, :watcher, [{{:ok, {true, true, true}}, {:ok, {true, true, :left}}}]},
        {"visible", :breaker, :visible,
         [{{:ok, {true, true, true}}, {:ok, {[:left, :right], [:left], []}}}]},
        {"not_told", :bystander, :watcher, [{{:ok, :nothing}, {:ok, {true, true, :left}}}]},
        {"trans_raises", :thrower, :follower, [{{:ok, :raised}, {:ok, :in}}]},
        {"trans_race", :racer, :racer, nil}
      ] do
    if name not in ["visible"], do: @tag(:full)

    test "#{name}: the model's outcomes, and two nodes show one of them", %{dir: dir} do
      outcomes = model(unquote(name), unquote(left), unquote(right))

      expect(unquote(Macro.escape(expected)), outcomes)

      seen =
        for _ <- 1..@trials,
            do: TwoNodes.run(dir, Fix.NodeNews, unquote(left), unquote(right))

      assert Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}"
    end
  end

  test "a second subscription and unsupported options stop the check" do
    for {body, text} <- [
          {":net_kernel.monitor_nodes(true); :net_kernel.monitor_nodes(true)", "a second"},
          {":net_kernel.monitor_nodes(true, [:nodedown_reason])", "with options"}
        ] do
      src = "defmodule Fix.NodeNewsOdd do\n  def run, do: (#{body})\nend\n"

      file =
        Path.join(System.tmp_dir!(), "gla_node_news_odd_#{System.unique_integer([:positive])}.ex")

      File.write!(file, src)

      r =
        Check.run(%{
          name: "node_news_odd",
          files: [file],
          clients: [c1: {Fix.NodeNewsOdd, :run, []}]
        })

      File.rm!(file)
      assert r.kind == :unsupported and r.reason =~ text, Check.format(r)
    end
  end
end
