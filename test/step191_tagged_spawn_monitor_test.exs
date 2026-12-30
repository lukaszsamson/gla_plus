defmodule GlaPlus.Step191TaggedSpawnMonitorTest do
  @moduledoc """
  Step 191. `spawn_opt` with `monitor: [tag: term]`: the message of the
  monitor has the term where `:DOWN` is, and the monitor is there when the
  process is. Each program is run on the BEAM too: what it shows must be an
  outcome of the model, and an outcome of the model that these runs need not
  show is named in the test.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000
  @file_ "test/fixtures/tagged_spawn_monitor.ex"
  @fix Fix.TaggedSpawnMonitor
  @runs 300

  setup_all do
    Loader.compile_file(@file_)
    :ok
  end

  defp check(fun, args, opts \\ []) do
    Check.run(
      Map.merge(
        %{
          name: "tagged_spawn_#{fun}",
          files: [@file_],
          clients: [alice: {@fix, fun, args}],
          checks: [:no_stray_messages, :no_leftover_processes]
        },
        Map.new(opts)
      )
    )
  end

  # The results of the model's runs, each once. (With several, the property
  # that there is one has a counterexample; all runs are explored for them.)
  defp model(fun, args, opts) do
    r =
      check(
        fun,
        args,
        [checks: [:one_outcome, :no_stray_messages, :no_leftover_processes]] ++ opts
      )

    assert (r.kind == :pass and r.exhaustive) or
             {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    r.terminals |> Enum.map(& &1.alice) |> Enum.uniq() |> Enum.sort()
  end

  # The results on the BEAM, each in a process of its own.
  defp beam(fun, args) do
    for _ <- 1..@runs, uniq: true do
      {pid, ref} = spawn_monitor(fn -> exit({:value, apply(@fix, fun, args)}) end)

      receive do
        {:DOWN, ^ref, :process, ^pid, {:value, value}} -> {:ok, value}
        {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
      after
        5_000 -> flunk("#{fun} did not end on the BEAM")
      end
    end
    |> Enum.sort()
  end

  # {function, arguments, outcomes, the ends the scenario expects}
  for {fun, args, outcomes, exits} <- [
        {:loaded, [], [ok: :loaded], []},
        {:abnormal, [], [ok: {:mine, :boom}], [spawned1: :boom]},
        {:mfa, [1], [ok: {{:job, 2}, :done}], [spawned1: :done]},
        {:linked, [], [ok: {{:mine, :boom}, :boom}], [spawned1: :boom]},
        {:linked_dies, [], [exit: :boom], [spawned1: :boom, alice: :boom]},
        {:empty, [], [ok: {:DOWN, :normal}], []},
        {:empty_linked, [], [ok: {{:DOWN, :boom}, :boom}], [spawned1: :boom]}
      ] do
    if fun not in [:loaded, :abnormal], do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's" do
      args = unquote(Macro.escape(args))
      outcomes = unquote(Macro.escape(outcomes))
      exits = unquote(Macro.escape(exits))
      assert model(unquote(fun), args, expect_exit: exits) == outcomes
      assert beam(unquote(fun), args) == outcomes
    end
  end

  # The child ends before the demonitor or after it. On the BEAM the first
  # needs the child to run between two calls of its parent, so the runs
  # need not show both.
  test "demonitor with :flush leaves no message, whenever the child ends" do
    outcomes = model(:flushed, [], [])
    assert outcomes == [ok: {:nothing, false}, ok: {:nothing, true}]
    assert beam(:flushed, []) -- outcomes == []
  end

  @tag :full
  test "demonitor without :flush can leave the tagged message" do
    outcomes = model(:not_flushed, [], [])
    assert outcomes == [ok: :nothing, ok: {:mine, :normal}]
    assert beam(:not_flushed, []) -- outcomes == []
  end

  test "a program that expects :DOWN from a tagged spawn has a counterexample" do
    r = check(:expects_down, [], finally: [{@fix, :got_down}])
    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "Fix.TaggedSpawnMonitor.got_down/1"
    assert Check.format(r) =~ "monitored with a tag"
    assert beam(:expects_down, []) == [ok: :tagged]
  end

  @tag :full
  test "an unknown monitor option raises badarg in the caller" do
    assert catch_error(apply(@fix, :with_unknown, [])) == :badarg
    r = check(:with_unknown, [])
    assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
    assert Check.format(r) =~ ":badarg"
  end

  @unread "a monitor option whose list is not written out in the call"
  # (the whole list a value: the message of any other option)
  @value "options other than link and monitor"
  for {fun, args, text} <- [
        {:with_alias, [], "the monitor option :alias (tag is the only one the model has)"},
        {:list_is_a_value, [[tag: :mine]], @unread},
        {:options_are_a_value, [[monitor: [tag: :mine]]], @value},
        {:options_are_a_value, [[:link, monitor: [tag: :mine]]], @value},
        {:two_tags, [], "the monitor option tag more than once"},
        {:two_monitors, [], "the option monitor more than once"},
        {:with_priority, [], "options other than link and monitor"}
      ] do
    if fun not in [:with_alias, :list_is_a_value], do: @tag(:full)

    test "unsupported: #{fun}(#{inspect(args)})" do
      text = unquote(fun) |> check(unquote(Macro.escape(args))) |> Check.format()
      assert text =~ "UNSUPPORTED  spawn_opt with " <> unquote(text)
    end
  end
end
