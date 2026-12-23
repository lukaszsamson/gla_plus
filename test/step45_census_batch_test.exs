defmodule GlaPlus.Step45CensusBatchTest do
  @moduledoc """
  Calls the census of open-source applications counted as missing, each
  as a small program compared with the BEAM: function captures of other
  modules, `function_exported?/3` with a computed name, bit operations
  and other BIFs, `struct!/2`, `put_in/3`, `pop_in/2`, `=~`, more ETS
  calls, `Node.self/0` and `nodes/0`, listing the process dictionary,
  `Process.sleep/1`, `persistent_term`, `counters`.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.C7, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/census7.ex")
    :ok
  end

  defp run(fun, exits) do
    r =
      Check.run(%{
        name: "c7_#{fun}",
        files: ["test/fixtures/census7.ex"],
        props: "scenarios/results_props.tla",
        observe: true,
        clients: [c1: {D, fun, []}],
        keep_alive: [:c1],
        expect_exit: exits,
        clock: :quiet,
        timer_budgets: %{idle: 0},
        bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 5}
      })

    results =
      for obs <- r.terminals || [] do
        case Value.get(obs, {:mv, "c1"}) do
          ["ok", v] -> Value.to_elixir(v)
          ["exit", v] -> {:exit, Value.to_elixir(v)}
        end
      end

    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  # what the function ends with on the BEAM, in a process of its own
  defp beam(fun) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(D, fun, [])}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
      {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
    end
  end

  for fun <- [
        :capture_remote,
        :capture_send,
        :capture_in_list,
        :capture_in_tuple,
        :improper,
        :exported,
        :bifs,
        :structs,
        :ets_more,
        :nodes,
        :pdict,
        :sleep,
        :pterm,
        :counters,
        :text
      ] do
    if fun not in [:ets_more], do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's" do
      expected = beam(unquote(fun))
      {r, results} = run(unquote(fun), [])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  test "dict from its own source, with its hash stubbed" do
    expected = beam(:dict)

    r =
      Check.run(%{
        name: "c7_dict",
        files: ["test/fixtures/census7.ex"],
        props: "scenarios/results_props.tla",
        observe: true,
        clients: [c1: {D, :dict, []}],
        stubs: %{{:erlang, :phash, 2} => {D, :one_slot}},
        bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000}
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert [obs] = r.terminals
    assert ["ok", v] = Value.get(obs, {:mv, "c1"})
    assert Value.to_elixir(v) == expected
  end

  # (the group leader was here too until step 36: step61_leader_uri_test.exs)
  test "md5 is still unsupported, and says so" do
    {r, _} = run(:md5, [])
    assert r.kind == :unsupported, Check.format(r)
  end
end
