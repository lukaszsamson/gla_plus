defmodule GlaPlus.Step55PrimitivesTest do
  @moduledoc """
  The runtime's primitives against the BEAM, one small program each:
  links and exit signals, monitors, aliases, timers, names, exceptions.
  Three review rounds found their bugs at this level, where a library
  that is translated from its own source can be right and the primitive
  under it wrong; so the cases are many and small.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000
  @compile {:no_warn_undefined, [Fix.Prim]}
  @file_ "test/fixtures/primitives.ex"

  setup_all do
    Loader.compile_file(@file_)
    {:ok, batches: ModelBatch.new()}
  end

  groups = fn funs, separate -> ModelBatch.groups(Enum.map(funs, &{&1, &1, []}), separate) end

  defp model(batches, group, mod, file, fun, exits, opts) do
    spec =
      Map.merge(
        %{
          name: "prim",
          files: [file],
          expect_exit: exits,
          clock: :quiet,
          bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 4}
        },
        opts
      )

    {r, results} = ModelBatch.run(batches, spec, mod, group, fun)
    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  defp beam(fun, mod \\ Fix.Prim) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(mod, fun, [])}) end)
    receive(do: ({:DOWN, ^ref, :process, ^pid, {:value, v}} -> v))
  end

  # the processes that are meant to end with an exit, per case
  @exits %{
    after_runs: [spawned1: :leaving],
    crash_takes_linked: [spawned1: :inner, spawned2: :inner],
    kill_trapping: [spawned1: :killed],
    monitor_name: [spawned1: :named],
    monitor_twice: [spawned1: :x],
    unlink_then_crash: [spawned1: :boom],
    raise_in_spawned: [spawned1: {%RuntimeError{message: "boom"}, []}],
    throw_in_spawned: [spawned1: {{:nocatch, :ball}, []}]
  }

  # A message sent through an alias that then ends: the receiver has it
  # only if it got to a receive first. Both happen on the BEAM (with a
  # process that sends to itself: lost, unless it is scheduled out in
  # between), so the model has both.
  @either %{
    alias_unalias: [{true, false, []}, {true, false, [:one]}],
    alias_demonitor: [[], [:before]]
  }

  for group <-
        groups.(
          ~w(link_dead link_dead_trapping linked_normal_exit kill_trapping unlink_then_crash
        exit_self_trapping exit_normal_to_other crash_takes_linked monitor_dead demonitor_flush
        demonitor_info monitor_twice monitor_name monitor_no_name alias_unalias alias_demonitor
        alias_ends_with_down alias_explicit_survives alias_of_other cancel_before cancel_after
        timer_order start_timer_shape timer_to_dead read_timer name_free_after_death
        send_to_no_name unregister_unknown raise_in_spawned throw_in_spawned after_runs
        catch_kinds reraise_keeps call_dead)a,
          [:monitor_dead | Map.keys(@exits)]
        ),
      {fun, _, _} <- group do
    if fun not in [:monitor_dead], do: @tag(:full)

    test "#{fun}", %{batches: batches} do
      fun = unquote(fun)
      expected = beam(fun)
      # (apply/3: each test has one constant for `fun`, which the compiler
      # would otherwise warn about as a key the map does not have)
      {r, results} =
        model(
          batches,
          unquote(Macro.escape(group)),
          Fix.Prim,
          @file_,
          fun,
          apply(Map, :get, [@exits, fun, []]),
          %{}
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)

      case apply(Map, :get, [@either, fun, nil]) do
        nil ->
          assert results == [expected]

        both ->
          assert expected in both
          assert results == both
      end
    end
  end

  describe "ETS between processes, and the Registry model" do
    setup do
      Loader.compile_file("test/fixtures/primitives2.ex")
      :ok
    end

    for group <-
          groups.(
            ~w(owner_dies heir_inherits give_away protected_table private_table named_table
          kinds lookups selects unique_two_processes duplicate_two_processes via_name_freed
          registry_dies unknown_registry)a,
            [:kinds, :registry_dies]
          ),
        {fun, _, _} <- group do
      if fun not in [:kinds], do: @tag(:full)

      test "#{fun}", %{batches: batches} do
        fun = unquote(fun)
        expected = beam(fun, Fix.Prim2)

        exits =
          apply(Keyword, :get, [[registry_dies: [spawned1: :killed, spawned2: :killed]], fun, []])

        {r, results} =
          model(
            batches,
            unquote(Macro.escape(group)),
            Fix.Prim2,
            "test/fixtures/primitives2.ex",
            fun,
            exits,
            %{shared_ets: true}
          )

        assert r.kind == :pass and r.exhaustive, Check.format(r)

        # (see registry_down in step46_models_test.exs)
        case unquote(fun == :unique_two_processes) do
          true -> assert expected in results and length(results) == 2
          false -> assert results == [expected]
        end
      end
    end
  end
end
