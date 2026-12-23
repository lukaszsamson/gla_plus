defmodule GlaPlus.Step62LazyEffectsTest do
  @moduledoc """
  Streams whose functions have effects (a send in the function of
  `Stream.map/2`, a receive in the one of `Stream.resource/3`): the effect
  happens when the stream is enumerated. Each compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.LazyFx

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, LazyFx}

  setup_all do
    Loader.compile_file("test/fixtures/lazy_fx.ex")
    :ok
  end

  for fun <- [
        :resource,
        :map,
        :each_run,
        :lazy,
        :filter_take,
        :flat_map,
        :transform,
        :transform3,
        :repeatedly,
        :unfold,
        :comprehension,
        :reduce_and_each,
        :two_stages,
        :with_index_chunk,
        :raise_in_stream,
        :pure
      ] do
    if fun not in [:flat_map], do: @tag(:full)

    test "#{fun}" do
      fun = unquote(fun)
      beam = Task.async(fn -> apply(LazyFx, fun, []) end) |> Task.await()

      r =
        Check.run(%{
          name: "lazyfx_#{fun}",
          files: ["test/fixtures/lazy_fx.ex"],
          clients: [c1: {LazyFx, fun, []}],
          keep_alive: [:c1],
          clock: :quiet,
          bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 2, max_stack: 16},
          props: "scenarios/results_props.tla",
          observe: true
        })

      assert r.kind == :pass and r.exhaustive, Check.format(r)

      results =
        for obs <- r.terminals do
          ["ok", v] = Value.get(obs, {:mv, "c1"})
          Value.to_elixir(v)
        end

      assert results == [beam]
    end
  end
end
