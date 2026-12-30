defmodule GlaPlus.Step215CallsTest do
  @moduledoc """
  The model gives what the BEAM gives for the same function
  (test/fixtures/step215_calls.ex, test/fixtures/erl/gla_named_fun.erl): a
  private function is not there for a call from outside, nor for OTP as a
  callback; a capture made from values is the function; the rest of a
  binary is a multiple of its unit; `function_exported?/3` refuses what is
  no name or arity; the name of an Erlang named fun is the fun's.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelBatch, RealRuns}
  alias Fix.Step215Calls, as: Fix
  @compile {:no_warn_undefined, [Fix, :gla_named_fun]}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000
  @fixture "test/fixtures/step215_calls.ex"
  @erl "test/fixtures/erl/gla_named_fun.erl"

  setup_all do
    Code.put_compiler_option(:ignore_module_conflict, true)
    GlaPlus.Loader.compile_file(@fixture)
    dir = Path.join(System.tmp_dir!(), "gla_named_fun_#{System.pid()}")
    File.mkdir_p!(dir)

    {:ok, :gla_named_fun} =
      :compile.file(to_charlist(@erl), [:debug_info, {:outdir, to_charlist(dir)}])

    :code.add_patha(to_charlist(dir))

    on_exit(fn ->
      :code.del_path(to_charlist(dir))
      File.rm_rf!(dir)
    end)

    {:ok, batches: ModelBatch.new(), ebin: dir}
  end

  @bounds %{max_mailbox: 6, min_int: -10, max_int: 5000, max_spawns: 4, max_stack: 60}
  @scenario %{name: "step215_calls", files: [@fixture], keep_alive: [:c1], bounds: @bounds}

  defp beam(mod, fun) do
    RealRuns.alone(fn ->
      {pid, ref} = spawn_monitor(fn -> exit({:value, apply(mod, fun, [])}) end)
      assert_receive {:DOWN, ^ref, :process, ^pid, {:value, value}}, 5_000
      value
    end)
  end

  undef = [spawned1: {:undef, []}]

  cases = [
    :private_local,
    :private_remote,
    :private_apply,
    :private_capture,
    :private_mapped,
    :private_of_variable,
    :private_arguments,
    :terminate,
    :public_terminate,
    :statem_terminate,
    private_spawn: undef,
    private_spawn_link: undef,
    private_plain_spawn: undef,
    continue: undef,
    call: undef,
    cast: undef
  ]

  for {fun, group} <- ModelBatch.functions(cases, :private_remote) do
    if fun != :private_remote, do: @tag(:full)

    test "#{fun}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(Fix, unquote(fun))

      {r, results} =
        ModelBatch.function(batches, @scenario, Fix, unquote(fun), unquote(Macro.escape(group)))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end
end
