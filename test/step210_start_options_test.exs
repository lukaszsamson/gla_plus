defmodule GlaPlus.Step210StartOptionsTest do
  # The options of a start, and other option lists that can have an entry
  # twice (test/fixtures/start_options.ex; docs/STEP41.md, step 210): the
  # model has the outcome that the BEAM has for the same call, or stops.
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelBatch}
  alias Fix.StartOptions, as: Fix
  @compile {:no_warn_undefined, [Fix]}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000
  @fixture "test/fixtures/start_options.ex"

  setup_all do
    Code.put_compiler_option(:ignore_module_conflict, true)
    GlaPlus.Loader.compile_file(@fixture)
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "start_options",
    files: [@fixture],
    keep_alive: [:c1],
    clock: :quiet,
    bounds: %{max_int: 300_000, max_spawns: 4, max_stack: 40, max_call_timeouts: 1}
  }

  # what the function gives in a fresh process (which takes along what it
  # started: names are free again when this returns)
  defp beam(fun, args) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(Fix, fun, args), left()}) end)
    assert_receive {:DOWN, ^ref, :process, ^pid, {:value, value, left}}, 5_000

    for p <- left do
      ref = Process.monitor(p)
      Process.exit(p, :kill)
      assert_receive {:DOWN, ^ref, :process, ^p, _}, 5_000
    end

    value
  end

  defp left do
    {:links, links} = Process.info(self(), :links)
    for p <- links, is_pid(p), do: tap(p, &Process.unlink/1)
  end

  # spawn_opt: of a start, every option with good and bad values
  @spawn_opts [
    # (the four of the report)
    [priority: :high],
    [priority: :bad],
    [bogus: 1],
    [link: true],
    [],
    [priority: :low],
    [priority: :normal],
    [priority: :max],
    [priority: 1],
    [fullsweep_after: 0],
    [fullsweep_after: 10],
    [fullsweep_after: -1],
    [fullsweep_after: :infinity],
    [min_heap_size: 1000],
    [min_heap_size: -1],
    [min_heap_size: :a],
    [min_bin_vheap_size: 1000],
    [min_bin_vheap_size: -1],
    [min_bin_vheap_size: :a],
    [max_heap_size: 0],
    [max_heap_size: -1],
    [max_heap_size: :a],
    [max_heap_size: %{size: 0}],
    [max_heap_size: %{size: 0, kill: true, error_logger: false, include_shared_binaries: true}],
    [max_heap_size: %{size: 0, other: 1}],
    [max_heap_size: %{}],
    [max_heap_size: %{kill: true}],
    [max_heap_size: %{size: -1}],
    [max_heap_size: %{size: 0, kill: 1}],
    [max_heap_size: %{size: 0, error_logger: 1}],
    [max_heap_size: %{size: 0, include_shared_binaries: 1}],
    [min_heap_size: 5000, max_heap_size: 0],
    [message_queue_data: :on_heap],
    [message_queue_data: :mixed],
    [async_dist: true],
    [async_dist: false],
    [async_dist: 1],
    [:monitor],
    [monitor: []],
    [monitor: [tag: :x]],
    [monitor: true],
    [link: nil],
    [link: [:bogus]],
    [:bogus],
    [1],
    [{}],
    [{:priority}],
    [{:priority, :high, 1}],
    [{"priority", :high}],
    [priority: :high, priority: :low],
    [priority: :bad, priority: :high],
    [priority: :high, priority: :bad],
    [priority: :high, bogus: 1],
    :link,
    nil,
    7,
    {:priority, :high},
    [{:priority, :high} | :x]
  ]

  @good [priority: :high]
  @bad [bogus: 1]

  # {function, arguments}
  @rows for(so <- @spawn_opts, do: {:start, [[spawn_opt: so]]}) ++
          for(
            fun <- [:start_link, :erlang, :erlang_named, :statem, :agent, :dynamic, :child],
            so <- [@good, @bad, [:link], [:monitor], :link],
            do: {fun, [[spawn_opt: so]]}
          ) ++
          [
            start_link: [[spawn_opt: [:link, :link]]],
            static_child: [[spawn_opt: @good]],
            raw: [[spawn_opt: @bad]],
            raw: [[spawn_opt: :link]],
            # the first of several
            start: [[spawn_opt: [], spawn_opt: @bad]],
            start: [[spawn_opt: @bad, spawn_opt: []]],
            start: [[{:spawn_opt, []}, {:spawn_opt}]],
            start: [[timeout: 5000, timeout: -1]],
            start: [[{:timeout, :infinity}, {:timeout}]],
            start: [[:timeout, {:timeout, :infinity}]],
            erlang: [[{:name}, {:name, :a, 1}]],
            slow: [[timeout: :infinity, timeout: 0]],
            slow: [[timeout: 5000, timeout: 0]],
            names: [[name: :so_a, name: :so_b]],
            names: [[name: :so_b, name: :so_a]],
            names: [[name: nil, name: :so_b]],
            names: [[name: :so_a, name: nil]],
            taken: [[name: :so_a, spawn_opt: @bad]],
            agent_names: [[name: :so_b, name: :so_a]],
            supervisor_names: [[name: :so_b, name: :so_a, strategy: :one_for_one]],
            supervisor_names: [[strategy: :one_for_one, strategy: :bad, name: :so_a]],
            dynamic_names: [[max_children: 0, max_children: 1, name: :so_b, name: :so_a]],
            dynamic_names: [[max_children: 1, max_children: 0, name: nil, name: :so_a]],
            task_names: [[max_children: 0, max_children: 1, name: :so_b, name: :so_a]],
            registry_names: [[keys: :unique, keys: :bad, name: :so_b, name: :so_a]],
            # timers: the last of several, and nothing else in the list
            timer: [0, []],
            timer: [0, [abs: false]],
            timer: [-5, [abs: false]],
            timer: [-5, [abs: true, abs: false]],
            timer: [0, [abs: true, abs: false]],
            timer: [0, [abs: 1]],
            timer: [0, [bogus: 1]],
            timer: [0, [:abs]],
            timer: [0, :x],
            erlang_timer: [[abs: false, bogus: 1]],
            erlang_timer: [[abs: false]],
            cancelled: [[info: true, info: false]],
            cancelled: [[info: false, info: true]],
            cancelled: [[async: true, async: false]],
            cancelled: [[async: false, async: true]],
            # tables, counters
            table: [[:ordered_set, :set, :public, :protected, keypos: 1, keypos: 2]],
            table: [[:bag, :duplicate_bag, :private, :public]],
            table: [[bogus: 1]],
            table: [[read_concurrency: 1]],
            set: [[protection: :public]],
            set: [[protection: :public, protection: :private]],
            counters: [[:atomics, :atomics]],
            counters: [[:write_concurrency]]
          ]

  @cases Enum.uniq(@rows)

  for group <- ModelBatch.indexed(@cases, []), {i, fun, args} <- group do
    # (the first eight are one run of TLC)
    if i >= 8, do: @tag(:full)

    test "#{i} #{fun} #{inspect(args)}: one outcome, the BEAM's", %{batches: batches} do
      args = unquote(Macro.escape(args))
      expected = beam(unquote(fun), args)

      {r, results} =
        ModelBatch.run(batches, @scenario, Fix, unquote(Macro.escape(group)), unquote(i))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert Enum.uniq(results) == [expected]
    end
  end

  # (the supervisor that is not started ends with :shutdown)
  @tag :full
  test "a child of a Supervisor whose start raises" do
    group = [{:static_child, :static_child, [[spawn_opt: @bad]]}]
    spec = Map.put(@scenario, :expect_exit, spawned1: :shutdown)
    {r, results} = ModelBatch.run(nil, spec, Fix, group, :static_child)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [beam(:static_child, [[spawn_opt: @bad]])]
  end

  # Without a clock a start with a time can give up at any moment
  # (max_call_timeouts: 1), one without a time never. The BEAM's two ends of
  # the first are the one with this init/1 and the one with a quick init/1.
  for {fun, options, given_up?} <- [
        {:infinity_first, [timeout: :infinity, timeout: 0], false},
        {:zero_first, [timeout: 0, timeout: :infinity], true},
        {:zero, [timeout: 0], true}
      ] do
    if given_up?, do: @tag(:full)

    test "#{inspect(options)}, an init/1 that takes time, no clock" do
      exits = if unquote(given_up?), do: [spawned1: :killed], else: []
      {r, results} = ModelBatch.single(Map.delete(@scenario, :clock), Fix, unquote(fun), exits)
      assert r.kind == :pass and r.exhaustive, Check.format(r)

      slow = beam(:slow, [unquote(options)])
      assert slow == {:error, :timeout} == unquote(given_up?)
      assert results == Enum.sort(Enum.uniq([slow, beam(:start, [[]])]))
    end
  end

  # ---- what stops the check, and what it says
  defp one(fun, args, extra) do
    spec = Map.merge(@scenario, Map.new(extra))
    group = [{fun, fun, args}]
    ModelBatch.run(nil, spec, Fix, group, fun)
  end

  for {fun, options, text} <- [
        {:start, [spawn_opt: [max_heap_size: 1000]],
         "spawn_opt: [max_heap_size: size] with a size"},
        {:start, [spawn_opt: [max_heap_size: %{size: 1000}]], "spawn_opt: [max_heap_size: size]"},
        {:start, [spawn_opt: [message_queue_data: :off_heap]], "async_signals: :all has that"},
        {:start, [spawn_opt: [scheduler: 1]], "spawn_opt: [scheduler: id]"},
        {:start, [spawn_opt: [link: []]], "spawn_opt: [link: options]"},
        {:start_link, [spawn_opt: [link: [:priority]]], "spawn_opt: [link: options]"},
        {:start, [spawn_opt: [:link]], "spawn_opt: [:link] of a start without a link"},
        {:start, [spawn_opt: [{:monitor}]], "spawn_opt: a monitor that is no pair"},
        {:start, [spawn_opt: [bogus: 1, scheduler: 1]], "spawn_opt: [scheduler: id]"},
        {:start, [{:spawn_opt}, {:spawn_opt, []}], "spawn_opt that is no pair"},
        {:start, [{:timeout}, {:timeout, 5}], "timeout that is no pair"},
        {:start, [timeout: -1, timeout: 5000], "timeout that is neither a time nor infinity"},
        {:start, [hibernate_after: :infinity, hibernate_after: 5], "option hibernate_after"},
        {:statem, [spawn_opt: [max_heap_size: 1000]], "spawn_opt: [max_heap_size: size]"},
        {:start, [name: :undefined], "the name :undefined"}
      ] do
    @tag :full
    test "#{fun} #{inspect(options)} stops the check, which says why" do
      {r, _} = one(unquote(fun), [unquote(Macro.escape(options))], [])
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "GenServer.start with"
      assert r.reason =~ unquote(text)
    end
  end

  @tag :full
  test "message_queue_data: :off_heap with async_signals: :all" do
    options = [spawn_opt: [message_queue_data: :off_heap]]
    {r, results} = one(:start, [options], async_signals: :all, clock: false)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert Enum.uniq(results) == [beam(:start, [options])]
  end
end
