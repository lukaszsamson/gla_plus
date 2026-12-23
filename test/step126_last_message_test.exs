defmodule GlaPlus.Step126LastMessageTest do
  @moduledoc """
  A death does not wait for the messages and requests that are on their
  way between two nodes, also without `async_signals`: they can arrive
  after it, be lost with the link behind it, or find another process
  under a name. What the dead process sent to a node is ahead of the
  news of its death there. And `demonitor` while the `DOWN` is on its
  way. (Fixture `test/fixtures/last_message.ex`; real nodes with
  `GlaPlus.TwoNodes` and `GlaPlus.ThreeNodes`. The last message that is
  lost with the link is in `test/step124_down_on_its_way_test.exs`.)

  What the nodes show has to be one of the model's outcomes; where the
  model has one outcome the nodes have to show it.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ThreeNodes, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @trials 3
  @fixture "test/fixtures/last_message.ex"
  @killed [expect_exit: [spawned1: :killed]]

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_last_message_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@fixture])
    :ok = ThreeNodes.compile(dir, [])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp check(name, clients, opts) do
    r =
      Check.run(
        Map.merge(
          %{
            name: "last_message_" <> name,
            files: [@fixture],
            clients: clients,
            keep_alive: Keyword.keys(clients),
            checks: [:one_outcome]
          },
          Map.new(opts)
        )
      )

    assert (r.kind == :pass and r.exhaustive) or
             {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    r
  end

  defp ends(r, who),
    do: Enum.sort(Enum.uniq(for t <- r.terminals, do: TwoNodes.norm(Enum.map(who, &t[&1]))))

  # what alice and bob returned
  defp two(name, left, right, opts \\ []) do
    r =
      check(
        name,
        [
          alice: {Fix.LastMessage, left, [{:pid, :bob}]},
          bob: {Fix.LastMessage, right, [{:pid, :alice}]}
        ],
        [nodes: [left: [:alice], right: [:bob]]] ++ opts
      )

    for [{:ok, a}, {:ok, b}] <- ends(r, [:alice, :bob]), do: {a, b}
  end

  defp three(name, [a, b, c], opts \\ []) do
    r =
      check(
        name,
        [
          alice: {Fix.LastMessage, a, [{:pid, :bob}, {:pid, :carol}]},
          bob: {Fix.LastMessage, b, [{:pid, :alice}, {:pid, :carol}]},
          carol: {Fix.LastMessage, c, [{:pid, :alice}, {:pid, :bob}]}
        ],
        [nodes: [a: [:alice], b: [:bob], c: [:carol]]] ++ opts
      )

    for [{:ok, x}, {:ok, y}, {:ok, z}] <- ends(r, [:alice, :bob, :carol]), do: {x, y, z}
  end

  defp real(dir, left, right) do
    for _ <- 1..@trials do
      {{:ok, a}, {:ok, b}} = TwoNodes.run(dir, Fix.LastMessage, left, right)
      {a, b}
    end
  end

  defp real3(dir, funs) do
    for _ <- 1..@trials do
      {{:ok, a}, {:ok, b}, {:ok, c}} = ThreeNodes.run(dir, Fix.LastMessage, funs)
      {a, b, c}
    end
  end

  defp among(seen, outcomes),
    do: assert(Enum.uniq(seen) -- outcomes == [], "the model has #{inspect(outcomes)}")

  # ---- what is on its way when a process ends

  @tag :full
  test "a message of another node arrives after the DOWN of a process", %{dir: dir} do
    funs = [:sends_late, :passes_on, :hears_death]
    outcomes = three("late", funs)
    assert outcomes == [{:sent, :passed, :later}, {:sent, :passed, :there}]
    assert three("late_async", funs, async_signals: true) == outcomes
    among(real3(dir, funs), outcomes)

    # (the noproc of a process of the own node does not wait either)
    funs = [:sends_late, :passes_on, :hears_noproc]
    assert three("late_noproc", funs) == outcomes
    among(real3(dir, funs), outcomes)
  end

  @tag :full
  test "a call: its monitor finds the first server, its request the second", %{dir: dir} do
    outcomes = two("restarts", :asks_big, :restarts, @killed)

    assert outcomes == [
             {{:exit, :killed}, 6},
             # (the second has handled the request)
             {{:exit, :killed}, 7},
             {{:exit, :noproc}, 6},
             {{:exit, :noproc}, 7},
             {{:ok, 1}, 6},
             {{:ok, 6}, 7}
           ]

    among(real(dir, :asks_big, :restarts), outcomes)
  end

  @tag :full
  test "a server answers and ends, and the link goes: the answer, or nodedown", %{dir: dir} do
    outcomes = two("bye", :asks_bye, :serves_bye)
    assert outcomes == [bye: :cut, nodedown: :cut]
    among(real(dir, :asks_bye, :serves_bye), outcomes)
  end

  # ---- what the dead process sent is ahead of the news

  @tag :full
  test "a last message to a name is ahead of the DOWN", %{dir: dir} do
    outcomes = [{{:last, :normal, :none}, :told}, {{:none, :normal, :none}, :told}]
    assert two("box", :boxes, :last_to_box) == outcomes
    among(real(dir, :boxes, :last_to_box), outcomes)
  end

  # (one of alice and anna is the carrier of the message: GlaKernel,
  # NameCarrier. The other takes the name.)
  @tag :full
  test "... and of noproc, also when the name was nobody's when it was sent", %{dir: dir} do
    none = {:ok, {:none, :noproc, :none}}
    last = {:ok, {:last, :noproc, :none}}

    for who <- [:alice, :anna],
        opts <- [[], [async_signals: true]],
        {box, says, outcomes} <- [
          {:boxes, :last_to_box,
           [[{:ok, {:last, :normal, :none}}], [{:ok, {:none, :normal, :none}}]]},
          {:boxes_gone, :last_to_box_tells, [[last], [none]]}
        ] do
      other = if who == :alice, do: :anna, else: :alice

      clients =
        [
          alice: {Fix.LastMessage, :idles, [{:pid, :bob}, {:pid, :anna}]},
          anna: {Fix.LastMessage, :idles, [{:pid, :bob}, {:pid, :alice}]},
          bob: {Fix.LastMessage, says, [{:pid, who}, {:pid, other}]}
        ]
        |> Keyword.replace!(who, {Fix.LastMessage, box, [{:pid, :bob}, {:pid, other}]})

      r =
        check(
          "#{box}_#{who}_#{length(opts)}",
          clients,
          [nodes: [left: [:alice, :anna], right: [:bob]]] ++ opts
        )

      assert ends(r, [who]) == outcomes
    end

    # (three nodes: alice is told through b, and takes the name while the
    # message is on its way)
    funs = [:boxes_gone, :passes_pongs, :tells_box]
    outcomes = three("gone_three", funs)

    assert outcomes == [
             {{:last, :noproc, :none}, :passed, :told},
             {{:none, :noproc, :none}, :passed, :told}
           ]

    among(real3(dir, funs), outcomes)
  end

  @tag :full
  test "a link to a process that is gone: its last message is ahead of noproc", %{dir: dir} do
    funs = [:links_gone, :passes, :ends_tells]
    assert three("links_gone", funs) == [{{:last, :noproc}, :passed, :told}]
    assert Enum.uniq(real3(dir, funs)) == [{{:last, :noproc}, :passed, :told}]
  end

  # ---- what nobody gets any more does not hold back what is behind it

  @tag :full
  test "a message to a process that ends, and one to a name behind it", %{dir: dir} do
    assert two("sends_two", :sends_two, :ends_first) == [sent: :got]
    assert Enum.uniq(real(dir, :sends_two, :ends_first)) == [sent: :got]
    assert two("helper", :helper_says, :boxes_hello) == [started: :got]
    assert Enum.uniq(real(dir, :helper_says, :boxes_hello)) == [started: :got]
  end

  # ---- demonitor while the DOWN is on its way

  @tag :full
  test "demonitor with :info, with :info and :flush, and without options", %{dir: dir} do
    for {fun, before} <- [
          unwatches_info: {false, :down},
          unwatches_flush_info: {false, :none},
          unwatches_plain: {true, :down}
        ] do
      outcomes = two(to_string(fun), fun, :tells_pongs)
      assert outcomes == [{before, :told}, {{true, :none}, :told}]
      among(real(dir, fun, :tells_pongs), outcomes)
    end
  end

  @tag :full
  test "... does not wait for the dead process's last message", %{dir: dir} do
    funs = [:unwatches_last, :passes, :ends_tells]
    outcomes = three("unwatches_last", funs)
    assert outcomes == [{:later, :passed, :told}, {:there, :passed, :told}]
    among(real3(dir, funs), outcomes)
  end

  test "the same on one node, with async_signals", %{dir: dir} do
    r =
      check("unwatches_here", [alice: {Fix.LastMessage, :unwatches_here, [0]}],
        async_signals: true
      )

    outcomes = ends(r, [:alice])
    assert outcomes == [[{:ok, {false, :down}}], [{:ok, {true, :none}}]]

    Code.prepend_path(dir)
    seen = for _ <- 1..@trials, do: [{:ok, apply(Fix.LastMessage, :unwatches_here, [100_000])}]
    among(seen, outcomes)
  end

  # ---- an alias that ends before the message arrives

  @tag :full
  test "a message through an alias that has ended is dropped when it arrives", %{dir: dir} do
    outcomes = two("alias", :unaliases, :sends_alias)
    assert outcomes == [{{:hello, :none}, :sent}, {{:none, :none}, :sent}]
    among(real(dir, :unaliases, :sends_alias), outcomes)
  end

  # ---- the steps of a node taken together

  @tag :full
  test "node_steps: :together, a last message on its way while both nodes use tables", %{dir: dir} do
    run = fn tag, opts ->
      check(
        "works_" <> tag,
        [
          alice: {Fix.LastMessage, :works, [{:pid, :bob}]},
          bob: {Fix.LastMessage, :works_cuts, [{:pid, :alice}]}
        ],
        [nodes: [left: [:alice], right: [:bob]]] ++ opts
      )
    end

    apart = run.("apart", [])
    together = run.("together", node_steps: :together)

    if System.get_env("GLA_NODE_STEPS") == nil do
      assert together.stats[:node_steps_first] == nil, Check.format(together)
      assert together.stats.distinct < apart.stats.distinct
    end

    assert Enum.sort(together.terminals) == Enum.sort(apart.terminals)

    outcomes =
      for {first, later, why} <- [
            {:last, :none, :noconnection},
            {:last, :none, :normal},
            {:none, :last, :noconnection},
            {:none, :last, :normal},
            # (the link took the message and the DOWN)
            {:none, :none, :noconnection}
          ],
          do: [{:ok, {3, first, later, why}}]

    assert ends(apart, [:alice]) == outcomes
    among(for({a, :cut} <- real(dir, :works, :works_cuts), do: [{:ok, a}]), outcomes)
  end
end
