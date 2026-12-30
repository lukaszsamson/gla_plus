defmodule GlaPlus.SpawnValuesTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  @file_ "test/fixtures/spawn_options.ex"
  @fix Fix.SpawnOptions
  @moduletag :tlc
  @moduletag :full

  test "known spawn options with invalid literal values give the BEAM error" do
    options = [
      priority: :bad,
      async_dist: :bad,
      message_queue_data: :bad,
      fullsweep_after: -1,
      min_heap_size: -1,
      min_bin_vheap_size: :bad,
      max_heap_size: %{size: 0, kill: 42},
      scheduler: -1,
      link: [:bad]
    ]

    calls =
      for {k, v} <- options,
          do: ":erlang.spawn_opt(fn -> :ok end, [{#{inspect(k)}, #{inspect(v)}}])"

    for {k, v} <- options do
      assert catch_error(:erlang.spawn_opt(fn -> :ok end, [{k, v}])) == :badarg
    end

    assert GlaPlus.Fuzz.compare(calls) == List.duplicate(:same, length(calls))
  end

  defp compare(fun, args, expected) do
    Loader.compile_file(@file_)
    actual = Task.await(Task.async(fn -> apply(@fix, fun, args) end))
    assert actual == expected

    r =
      Check.run(%{
        name: "spawn_values_#{fun}",
        files: [@file_],
        clients: [alice: {@fix, fun, args}],
        checks: [:one_outcome, :no_leftover_processes],
        bounds: %{max_int: 2000, max_spawns: 1}
      })

    if actual == :started do
      assert r.kind == :unsupported and r.reason =~ "spawn_opt", Check.format(r)
    else
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.terminals == [%{alice: {:ok, actual}}]
    end
  end

  test "invalid lists, monitor modes and sizes raise in the caller for functions and MFAs" do
    compare(:invalid, [], List.duplicate(:badarg, 15))
  end

  test "validate options and monitor lists supplied as values" do
    for args <- [
          [[:monitor | :tail], [{:tag, 1} | :tail]],
          [[monitor: [unknown: :value]], [alias: :bad]],
          [[priority: :invalid], [:bogus]]
        ] do
      compare(:dynamic, args, List.duplicate(:badarg, 4))
    end
  end

  test "priority links and monitors are accepted only from OTP 28" do
    expected = if String.to_integer(System.otp_release()) >= 28, do: :started, else: :badarg
    for fun <- [:priority_link, :priority_monitor], do: compare(fun, [], expected)
  end

  test "only the final heap limit applies" do
    compare(:repeated_heap, [], :started)
  end
end
