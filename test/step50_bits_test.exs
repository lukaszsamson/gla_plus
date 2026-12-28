defmodule GlaPlus.Step50BitsTest do
  @moduledoc """
  Binaries with fields that are not whole bytes (a run of integer fields
  that fills whole bytes: `<<fin::1, rsv::3, type::4, len::16>>`), and
  little-endian and signed integers, built and matched. Results are
  compared with the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch}
  alias Fix.Bits, as: D

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [D]}

  setup_all do
    Loader.compile_file("test/fixtures/bits.ex")
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "bits",
    files: ["test/fixtures/bits.ex"],
    keep_alive: [:c1],
    clock: :quiet,
    timer_budgets: %{idle: 0},
    bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 5}
  }

  # what the function ends with on the BEAM, in a process of its own
  defp beam(fun) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(D, fun, [])}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
      {:DOWN, ^ref, :process, ^pid, reason} -> {:exit, reason}
    end
  end

  cases = [:frames, :nibbles, :literals, :endian, :truncation]

  for {fun, group} <- ModelBatch.functions(cases, :frames) do
    if fun != :frames, do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(unquote(fun))

      {r, results} =
        ModelBatch.function(batches, @scenario, D, unquote(fun), unquote(Macro.escape(group)))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end
end
