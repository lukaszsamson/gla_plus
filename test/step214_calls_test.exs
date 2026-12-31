defmodule GlaPlus.Step214CallsTest do
  @moduledoc """
  What the functions that take a server do with a term that names none
  (test/fixtures/server_refs.ex; the table is in docs/STEP41.md, step 214).
  Every expectation is what the same function gives on the BEAM, here, in a
  fresh process. Two nodes: test/step214_nodes_test.exs.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelBatch}
  alias Fix.ServerRefs, as: Fix
  @compile {:no_warn_undefined, [Fix]}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000
  @fixture "test/fixtures/server_refs.ex"

  setup_all do
    Code.put_compiler_option(:ignore_module_conflict, true)
    GlaPlus.Loader.compile_file(@fixture)
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "server_refs",
    files: [@fixture],
    keep_alive: [:c1],
    clock: :quiet,
    bounds: %{max_mailbox: 5, min_int: 0, max_int: 5000, max_spawns: 2, max_stack: 60}
  }

  defp beam(fun, args), do: Task.await(Task.async(Fix, fun, args), 10_000)

  test "a server named :down on this node is a local reference" do
    {r, results} = ModelBatch.run(nil, @scenario, Fix, [{:down, :down_name, []}], :down)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [beam(:down_name, [])]
  end

  @fast [:whereis, :call, :erl_call, :cast, :stop, :erl_stop, :terminate, :sm_call]
  @slow ~w(whereis_closure erl_call_infinity sm_call_clean erl_cast sm_cast stop_time
           erl_stop_time sm_stop terminate_infinity get_state agent_get agent_update agent_cast
           agent_stop supervisor_children supervisor_stop dynamic_children)a
  # (:request: only a pid or a name, see below)
  @ops @fast ++ @slow

  test "the table has all the operations" do
    assert Enum.sort([:request | @ops]) == Enum.sort(Fix.ops())
  end

  @tables for op <- @ops, do: {:all, [op]}
  @servers for op <- @ops,
               ref <- [:pid, :name, :name_here, :pid_here, :name_nested],
               do: {:one, [op, ref]}

  for group <- ModelBatch.tiered(@tables ++ @servers, length(@fast), 32),
      {i, fun, args} <- group do
    if i >= length(@fast), do: @tag(:full)

    test "#{i} #{fun} #{inspect(args)}: one outcome, the BEAM's", %{batches: batches} do
      args = unquote(Macro.escape(args))

      {r, results} =
        ModelBatch.run(batches, @scenario, Fix, unquote(Macro.escape(group)), unquote(i))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert Enum.uniq(results) == [beam(unquote(fun), args)]
    end
  end

  @tag :full
  test "a request to a server that is no pid and no name stops the check" do
    {r, _} = ModelBatch.run(nil, @scenario, Fix, [{:request, :all, [:request]}], :request)
    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ ":gen_server.send_request to a server that is not given as a pid"
  end
end
