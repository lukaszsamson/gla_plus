defmodule GlaPlus.Step207CodeServerOpsTest do
  # ets:whereis/1 and erlang:module_loaded/1 (test/fixtures/code_server_ops.ex):
  # the model gives what the BEAM gives for the same function, or stops. And
  # where Laws.cleanup_on_return/2 and resources_released/2 differ.
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws, ModelBatch, Operation}
  alias Fix.CodeServerOps, as: Ops
  @compile {:no_warn_undefined, [Ops, Fix.TwoCleanupLaws]}

  @moduletag :tlc
  @moduletag timeout: 300_000
  @fixture "test/fixtures/code_server_ops.ex"

  setup_all do
    Code.put_compiler_option(:ignore_module_conflict, true)
    GlaPlus.Loader.compile_file(@fixture)
    :ok
  end

  @scenario %{
    name: "code_server_ops",
    files: [@fixture],
    keep_alive: [:c1],
    bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 2, max_stack: 40}
  }

  defp run(fun, extra \\ []),
    do: ModelBatch.single(Map.merge(@scenario, Map.new(extra)), Ops, fun, [])

  # In a process of its own, which ends before this returns: its tables are
  # gone then.
  defp beam(fun) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(Ops, fun, [])}) end)
    assert_receive {:DOWN, ^ref, :process, ^pid, {:value, value}}, 5_000

    for table <- [:cso_shared, :cso_db],
        owner = :ets.info(table, :owner),
        is_pid(owner),
        do: stop(owner)

    value
  end

  defp stop(pid) do
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}, 5_000
  end

  for fun <- [:by_reference, :handed_on, :no_table, :no_name, :loaded_no_atom] do
    test "#{fun}: the BEAM's answer" do
      {r, results} = run(unquote(fun))
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [beam(unquote(fun))]
    end
  end

  test "a table of another process: with shared_ets as on the BEAM, else the check stops" do
    {r, results} = run(:of_another, shared_ets: true)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [beam(:of_another)]

    {r, _} = run(:of_another)
    assert r.kind == :unsupported
    assert r.reason =~ "set shared_ets: true"
  end

  test "the owner ends meanwhile: each answer of the BEAM is one of the model" do
    {r, results} = run(:race, shared_ets: true)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == Enum.sort([:badarg, :undefined, [k: 1]])
    assert Enum.uniq(for _ <- 1..200, do: beam(:race)) -- results == []
  end

  test "module_loaded/1 is true for the scenario's modules and the libraries" do
    {r, results} = run(:loaded)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [beam(:loaded)] and results == [{true, [true, true, true, true]}]
    assert Enum.any?(r.assumptions, &(&1 =~ "erlang:module_loaded/1 is true"))
  end

  test "module_loaded/1 of another module stops the check, which names it" do
    {r, _} = run(:loaded_unknown)
    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "erlang:module_loaded/1 of cso_no_such_module, which is neither"
    refute beam(:loaded_unknown)
  end

  describe "cleanup_on_return/2 is not resources_released/2 of the whole function" do
    # {program, other clients, options, the kind of each law}
    for {name, client, more, resource, kind} <- [
          {"a process of another client", :idle, [clients: [bob: :starts]], :workers, :processes},
          {"a process of a process", :grandchild, [], :workers, :processes},
          {"a client that exits", :exits, [expect_exit: [owner: :boom]], :timers, :timers}
        ] do
      @tag :full
      test "#{name}" do
        cleanup = laws(unquote(Macro.escape({client, more})), cleanup: unquote(resource))

        assert {cleanup.kind, cleanup.property} ==
                 {:counterexample, "GlaPlus.Laws.Distributed.cleanup_on_return/3"},
               Check.format(cleanup)

        released = laws(unquote(Macro.escape({client, more})), released: unquote(kind))
        assert released.kind == :pass and released.exhaustive, Check.format(released)
      end
    end

    # (a difference until this was mended: resources_released/2 took a timer
    # for pending only if its receiver was a living process)
    test "a timer for a name nobody has is left for both, as on the BEAM" do
      GlaPlus.Loader.compile_file("test/fixtures/two_cleanup_laws.ex")
      timer = Fix.TwoCleanupLaws.free_name(true)
      assert is_integer(Process.read_timer(timer))
      Process.cancel_timer(timer)

      for {law, property} <- [
            cleanup: "GlaPlus.Laws.Distributed.cleanup_on_return/3",
            released: "GlaPlus.Laws.resources_released/2"
          ] do
        r = laws({{:free_name, [false]}, []}, [{law, :timers}])
        assert r.kind == :counterexample, Check.format(r)
        if law == :cleanup, do: assert(r.property == property)
      end
    end
  end

  defp laws({client, more}, [{law, kind}]) do
    call = fn
      {fun, args} -> {Fix.TwoCleanupLaws, fun, args}
      fun -> {Fix.TwoCleanupLaws, fun, []}
    end

    others = for {name, fun} <- Keyword.get(more, :clients, []), do: {name, call.(fun)}

    Check.run(%{
      name: "two_laws_#{law}",
      files: ["test/fixtures/two_cleanup_laws.ex"],
      modules: [Operation],
      clients: [{:owner, call.(client)} | others],
      keep_alive: [:owner],
      clock: :quiet,
      expect_exit: Keyword.get(more, :expect_exit, []),
      bounds: %{max_int: 5000, max_spawns: 2},
      invariants: [
        case law do
          :cleanup ->
            Laws.cleanup_on_return(:owner, [kind])

          :released ->
            Laws.resources_released([:whole], allow: Operation.kinds() -- [kind])
        end
      ]
    })
  end
end
