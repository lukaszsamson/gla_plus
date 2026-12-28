defmodule GlaPlus.Step61LeaderUriTest do
  @moduledoc """
  Group leaders (`group_leader/0,2`) and `URI`, compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}
  alias GlaPlus.TLC.Value
  alias Fix.Batch61

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, Batch61}

  setup_all do
    Loader.compile_file("test/fixtures/batch61.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @b61 %{
    name: "b61",
    files: ["test/fixtures/batch61.ex"],
    bounds: %{
      max_mailbox: 4,
      min_int: 0,
      max_int: 1_000_000,
      max_spawns: 2,
      max_timer_fires: 0
    }
  }

  defp run(name, fun, args) do
    r =
      Check.run(
        Map.merge(@b61, %{
          name: "b61_#{name}",
          clients: [c1: {Batch61, fun, args}],
          props: "scenarios/results_props.tla",
          observe: true
        })
      )

    results =
      for obs <- r.terminals || [] do
        case Value.get(obs, {:mv, "c1"}) do
          ["ok", v] -> Value.to_elixir(v)
          ["exit", _] -> :exit
        end
      end

    {r, results}
  end

  defp on_beam(fun, args) do
    Task.async(fn -> apply(Batch61, fun, args) end) |> Task.await()
  end

  for fun <- [
        :leader_inherited,
        :leader_swapped,
        :leader_of_another,
        :leader_of_the_dead,
        :leader_not_a_pid
      ] do
    if fun not in [:leader_inherited], do: @tag(:full)

    test "group leader: #{fun}" do
      {r, results} = run(unquote(fun), unquote(fun), [])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [on_beam(unquote(fun), [])]
    end
  end

  test "a message to the group leader the run starts with stops the run" do
    {r, _} = run(:leader_asked, :leader_asked, [])
    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "group leader"
  end

  examples = [
    {:uri, ["http://user:pw@Example.com:8080/a/b?x=1&y=2#top"]},
    {:uri, ["HTTPS://example.com"]},
    {:uri, ["//[::1]:4000/x"]},
    {:uri, ["/just/a/path?q"]},
    {:uri, ["mailto:someone@example.com"]},
    {:uri, ["ws://h:080"]},
    {:uri, ["foo://h:999999#"]},
    {:uri, [""]},
    {:uri_struct, ["http://localhost:4000/live"]},
    {:uri_round, ["http://user@example.com:8080/a?b=c#d"]},
    {:uri_round, ["https://example.com:443/"]},
    {:uri_round, ["//[::1]:4000/x"]},
    {:uri_encode, ["a b&c/d?é"]},
    {:uri_decode, ["a%20b+c%2Fd"]},
    {:uri_decode, ["bad%2"]},
    {:uri_query, [%{"a" => "1 2", "b" => "x&y"}]},
    {:uri_decode_query, ["a=1+2&b=x%26y&c"]},
    {:uri_port, ["https"]},
    {:uri_port, ["gopher"]},
    {:uri_append, ["http://example.com/a?q=1", "/b"]},
    {:uri_merge, ["http://example.com/a/b", "../c?d"]}
  ]

  for group <- ModelBatch.indexed(examples, [17]), {i, fun, [first | _] = args} <- group do
    if i != 17, do: @tag(:full)

    test "URI #{i}: #{fun} #{inspect(first)}", %{batches: batches} do
      fun = unquote(fun)
      args = unquote(Macro.escape(args))
      beam = try(do: {:ok, on_beam_plain(fun, args)}, rescue: (e -> {:raise, e.__struct__}))

      case beam do
        {:ok, value} ->
          {r, results} =
            ModelBatch.run(batches, @b61, Batch61, unquote(Macro.escape(group)), unquote(i))

          assert r.kind == :pass and r.exhaustive, Check.format(r)
          assert results == [value]

        {:raise, _} ->
          {r, results} = run("uri#{unquote(i)}", fun, args)
          assert r.kind in [:pass, :inconclusive], Check.format(r)
          assert results == [:exit]
      end
    end
  end

  defp on_beam_plain(fun, args), do: apply(Batch61, fun, args)
end
