defmodule GlaPlus.Step213ViaModulesTest do
  @moduledoc """
  Names `{:via, module, name}` with a module of the scenario: its
  functions are called in the model as OTP and Elixir call them, in the same
  process and in the same order (test/fixtures/via_modules.ex; the table is
  in docs/STEP41.md, step 213). Every expectation is what the same function
  gives on the BEAM, here, in a fresh process. A race is run on the BEAM once
  for each of its ways, with waits that lead there.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelBatch}
  alias Fix.ViaMods.{Loose, Served, Table}
  alias Fix.ViaMods, as: Fix
  @compile {:no_warn_undefined, [Fix]}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000
  @fixture "test/fixtures/via_modules.ex"

  setup_all do
    Code.put_compiler_option(:ignore_module_conflict, true)
    GlaPlus.Loader.compile_file(@fixture)
    {:ok, batches: ModelBatch.new()}
  end

  # (allow_crash: starts whose init/1, or whose module, fails)
  @scenario %{
    name: "via_modules",
    files: [@fixture],
    keep_alive: [:c1],
    shared_ets: true,
    allow_crash: true,
    bounds: %{max_mailbox: 5, min_int: 0, max_int: 5000, max_spawns: 5, max_stack: 40}
  }

  # what the function gives in a fresh process, and nothing of it is left
  defp beam(fun, args) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(Fix, fun, args), left()}) end)
    assert_receive {:DOWN, ^ref, :process, ^pid, {:value, value, left}}, 10_000

    for p <- left do
      ref = Process.monitor(p)
      Process.exit(p, :kill)
      assert_receive {:DOWN, ^ref, :process, ^p, _}, 5_000
    end

    value
  end

  defp left do
    {:links, links} = Process.info(self(), :links)
    for p <- links, is_pid(p), do: tap(p, &Process.unlink/1)
  end

  @odd [
    {:ret, :undefined},
    {:ret, :what},
    {:error, :boom},
    {:exit, :boom},
    {:throw, :ball},
    {:throw, {:ok, 7}}
  ]

  # ---- a server under a name that is looked up
  @lookups for op <- ~w(whereis call erl_call erl_call2 sm_call stop erl_stop
                        get_state terminate request)a,
               act <- [:server, :dead] ++ @odd,
               do: {:use, [op, act]}

  # (what waits for itself for ever is left out)
  @selves for op <- ~w(whereis call erl_call sm_call stop get_state)a, do: {:use, [op, :self]}

  @casts for op <- ~w(cast erl_cast sm_cast)a,
             act <- [:deliver, {:error, {:badarg, {:name, :msg}}}] ++ @odd,
             do: {:use, [op, act]}

  # ---- starts
  @ok {:ret, {:ok, 1}}
  @inits [
    {:ret, :ignore},
    {:ret, {:stop, :why}},
    {:ret, {:stop, :normal}},
    {:ret, {:error, :why}},
    {:ret, :what},
    {:error, :boom},
    {:exit, :boom},
    {:throw, :ignore}
  ]
  # (after a register_name/2 that says no the module is asked again)
  @answers [[w: :dead], [r: {:ret, :no}]] ++
             for(act <- tl(@odd), do: [w: act]) ++
             for(act <- tl(@odd), do: [r: act]) ++
             [[w: {:ret, :undefined}]]
  @unregisters for act <- [{:ret, :what}, {:error, :late}, {:exit, :late}, {:throw, :late}],
                   init <- [{:ret, :ignore}, {:ret, {:stop, :why}}, {:error, :boom}],
                   do: {[u: act], init}

  @ways [{[], @ok}] ++
          for(acts <- @answers, do: {acts, @ok}) ++
          for(init <- @inits, do: {[], init}) ++ @unregisters

  @starts for(op <- ~w(start_link erl_start)a, {acts, i} <- @ways, do: {:start, [op, acts, i]}) ++
            for({acts, i} <- @ways, do: {:start, [:sm_start_link, acts, i]}) ++
            for(
              op <- ~w(start erl_start_link sm_start agent supervisor dynamic)a,
              acts <- [[], [w: :dead], [r: {:ret, :no}], [r: {:error, :boom}]],
              do: {:start, [op, acts, @ok]}
            ) ++
            for(init <- [{:error, :boom}, {:exit, :boom}], do: {:start, [:agent, [], init]})

  @cases @lookups ++ @selves ++ @casts ++ [{:use, [:bad_time, :server]}] ++ @starts

  # (the fast tier has one run of TLC with a start of each kind)
  @first [
    {:use, [:call, :server]},
    {:use, [:cast, {:error, {:badarg, {:name, :msg}}}]},
    {:start, [:start_link, [], @ok]},
    {:start, [:start_link, [r: {:ret, :no}], @ok]},
    {:start, [:start_link, [], {:ret, :ignore}]},
    {:start, [:start_link, [], {:error, :boom}]},
    {:start, [:sm_start_link, [w: {:ret, :undefined}], @ok]},
    {:start, [:erl_start, [r: {:error, :boom}], @ok]}
  ]

  # (spread, so that no run of TLC has only starts that end in a crash: that
  # one would count as vacuous)
  @rest (@cases -- @first)
        |> Enum.with_index()
        |> Enum.sort_by(fn {_, i} -> {rem(i, 30), i} end)
        |> Enum.map(&elem(&1, 0))

  for group <- ModelBatch.indexed(@first ++ @rest, []), {i, fun, args} <- group do
    if i >= 8, do: @tag(:full)

    test "#{i} #{fun} #{inspect(args)}: one outcome, the BEAM's", %{batches: batches} do
      expected = beam(unquote(fun), unquote(Macro.escape(args)))

      {r, results} =
        ModelBatch.run(batches, @scenario, Fix, unquote(Macro.escape(group)), unquote(i))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert Enum.uniq(results) == [expected]
    end
  end

  # ---- whole lives, and races
  defp model(fun, args, extra \\ %{}) do
    scenario = Map.merge(@scenario, extra)
    {r, results} = ModelBatch.run(nil, scenario, Fix, [{fun, fun, args}], fun)
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    results |> Enum.uniq() |> Enum.sort()
  end

  for fun <- [:life, :tree, :agent], mod <- [Table, Served] do
    @tag :full
    test "#{fun} with names in #{inspect(mod)}: one outcome, the BEAM's" do
      # (:quiet: the supervisor's time for the end of a child does not pass)
      results = model(unquote(fun), [unquote(mod)], %{clock: :quiet})
      assert results == [beam(unquote(fun), [unquote(mod)])]
    end
  end

  # (the last: the second start finds the name free, is told no, and by then
  # the first has given the name up)
  @failing [[0, 300, 0, 0], [300, 0, 0, 0], [0, 100, 400, 0], [100, 0, 150, 200]]

  # {function, module, [times], the number of outcomes}
  for {fun, mod, ways, n} <- [
        {:starts, Table, [[0, 200, 0], [200, 0, 0]], 2},
        {:starts, Served, [[0, 200, 0], [200, 0, 0]], 2},
        {:starts, Loose, [[0, 300, 50], [300, 0, 50], [0, 100, 300], [100, 0, 300]], 4},
        {:call_and_death, Table, [[0, 200, 0], [200, 0, 0], [100, 0, 400]], 3},
        {:call_and_death, Served, [[0, 200, 0], [200, 0, 0], [100, 0, 400]], 3},
        {:failing, Table, @failing, 4},
        {:failing, Served, @failing, 4}
      ] do
    @tag :full
    test "#{fun} with names in #{inspect(mod)}: the BEAM's outcomes and no other" do
      ways = unquote(ways)
      seen = for times <- ways, do: beam(unquote(fun), [unquote(mod) | times])
      seen = seen |> Enum.uniq() |> Enum.sort()
      assert length(seen) == unquote(n)
      assert model(unquote(fun), [unquote(mod) | Enum.map(hd(ways), fn _ -> 1 end)]) == seen
    end
  end

  @tag :full
  test "PartitionSupervisor, as a module of the scenario" do
    extra = %{
      modules: [PartitionSupervisor],
      clock: :quiet,
      stubs: %{
        {System, :schedulers_online, 0} => {Fix, :two},
        {PartitionSupervisor, :ensure_registry, 0} => {Fix, :registry},
        {Registry, :lock, 3} => {Fix, :lock}
      }
    }

    assert model(:partitions, [], extra) == [beam(:partitions, [])]
  end

  # ---- what stops the check, and what it says
  @tag :full
  test "a user tuple cannot mark a start as already looked up" do
    assert beam(:marker, []) == :badarg
    {r, _} = ModelBatch.run(nil, @scenario, Fix, [{:marker, :marker, []}], :marker)
    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "with a name other than"
  end

  @tag :full
  test ":global stays the model's own, also as a module of the scenario" do
    group = [{:call, :unknown, [:call, :global]}]
    {r, _} = ModelBatch.run(nil, Map.put(@scenario, :modules, [:global]), Fix, group, :call)
    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "a :via name of the module global: only Registry"
  end

  for {fun, op, module, function, use} <- [
        {:half, :start, "Fix.ViaMods.Half", "register_name/2", "a start"},
        {:half, :cast, "Fix.ViaMods.Half", "send/2", "a cast"},
        {:unknown, :start, "String", "whereis_name/1", "a start"},
        {:unknown, :whereis, "String", "whereis_name/1", "a lookup"},
        {:unknown, :call, "String", "whereis_name/1", "a lookup"},
        {:unknown, :sm_call, "String", "whereis_name/1", "a call"},
        {:unknown, :cast, "String", "send/2", "a cast"},
        {:unknown, :stop, "String", "whereis_name/1", "a lookup"},
        {:unknown, :request, "String", "whereis_name/1", ":gen_server.send_request"}
      ] do
    @tag :full
    test "#{fun} #{op}: a module without the callback stops the check" do
      op = unquote(op)
      {r, _} = ModelBatch.run(nil, @scenario, Fix, [{op, unquote(fun), [op]}], op)
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "a :via name of the module #{unquote(module)}: only Registry"
      assert r.reason =~ "no #{unquote(module)}.#{unquote(function)}, which #{unquote(use)} calls"
    end
  end
end
