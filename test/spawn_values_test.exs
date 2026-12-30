defmodule GlaPlus.SpawnValuesTest do
  use ExUnit.Case, async: false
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
end
