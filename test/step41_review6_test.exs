defmodule GlaPlus.Step41Review6Test do
  @moduledoc """
  Review round 6: programs on which the model and the BEAM disagreed.
  Each is run on the BEAM and in the model; the model must have the
  BEAM's result as its only outcome.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader, ModelBatch, RealRuns, Replay}
  alias GlaPlus.TLC.Value
  alias Fix.R6

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000
  @compile {:no_warn_undefined, [R6]}
  @file_ "test/fixtures/review6.ex"

  setup_all do
    Loader.compile_file(@file_)
    {:ok, batches: ModelBatch.new()}
  end

  @scenario %{
    name: "r6",
    files: [@file_],
    clock: :quiet,
    timer_budgets: %{idle: 0},
    bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 3}
  }

  defp scenario(fun, opts) do
    @scenario
    |> Map.merge(%{
      name: "r6_#{fun}",
      clients: [c1: {R6, fun, []}],
      props: "scenarios/results_props.tla",
      observe: true
    })
    |> Map.merge(Map.new(opts))
  end

  defp model(fun, opts \\ []) do
    r = Check.run(scenario(fun, opts))

    results =
      for obs <- r.terminals || [] do
        case Value.get(obs, {:mv, "c1"}) do
          ["ok", v] -> Value.to_elixir(v)
          ["exit", v] -> {:exit, Value.to_elixir(v)}
        end
      end

    {r, results |> Enum.uniq() |> Enum.sort()}
  end

  defp beam(fun) do
    RealRuns.alone(fn ->
      {pid, ref} = spawn_monitor(fn -> exit({:value, apply(R6, fun, [])}) end)

      receive do
        {:DOWN, ^ref, :process, ^pid, {:value, v}} -> v
      end
    end)
  end

  cases = [
    nil_name: [],
    register_nil: [],
    register_twice: [],
    spawned_waits: [],
    stop_dead_noproc: [spawned1: :killed],
    stop_dead_normal: [spawned1: :killed],
    stop_self: [],
    stop_self_server: [],
    stop_lookalike: [],
    demonitor_other: [],
    closure_param: [],
    closure_param_enum: []
  ]

  for {fun, group} <- ModelBatch.functions(cases, nil) do
    @tag :full
    test "#{fun}: as on the BEAM", %{batches: batches} do
      {r, results} =
        ModelBatch.function(batches, @scenario, R6, unquote(fun), unquote(Macro.escape(group)))

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [beam(unquote(fun))]
    end
  end

  # (since step 41 of the notes: the start gives up, within the bound
  # max_call_timeouts; the process it killed is the one the run started)
  @tag :full
  test "a start with a finite timeout gives up as on the BEAM" do
    assert beam(:start_timeout) == {:error, :timeout}

    {r, results} =
      model(:start_timeout,
        bounds: %{max_mailbox: 4, min_int: 0, max_int: 5000, max_spawns: 3, max_call_timeouts: 1},
        expect_exit: [spawned1: :killed]
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [{:error, :timeout}]
  end

  # (since step 33: the request goes through OTP's own gen:call, whose tag
  # is the improper list [alias | ref], and the kernel answers get_state)
  @tag :full
  test "sys:get_state of a GenServer, through sys and written out by hand" do
    for {fun, expected} <- [sys_get_state: 7, sys_by_hand: {:ok, 7}] do
      assert beam(fun) == expected
      {r, results} = model(fun)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [expected]
    end
  end

  test "another sys request to a GenServer is not answered by the model, and says so" do
    assert beam(:sys_suspend) == :ok
    {r, _} = model(:sys_suspend)
    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "sys request"
  end

  test "a translation that does not finish in time is inconclusive, TLC is not started" do
    r = Check.run(scenario(:nil_name, translate_timeout: 0))
    assert r.kind == :inconclusive
    assert r.reason =~ "translation"
  end

  describe "replay" do
    setup do
      {r, _} = model(:exits_normal)
      {:ok, r: r, scenario: scenario(:exits_normal, [])}
    end

    @tag :full
    test "without an expectation there is no verdict", %{r: r, scenario: scenario} do
      path =
        Path.join(System.tmp_dir!(), "gla_r6_replay_#{System.unique_integer([:positive])}.exs")

      File.write!(path, Replay.script(%{r | trace: r.trace || []}, scenario))
      {out, code} = System.cmd("elixir", [path], stderr_to_stdout: true)
      File.rm(path)
      assert out =~ "NO VERDICT"
      refute out =~ "REPRODUCED"
      assert code == 2
    end

    @tag :full
    test "a client that ends with exit(:normal) is not reported as waiting", %{
      r: r,
      scenario: scenario
    } do
      path =
        Path.join(System.tmp_dir!(), "gla_r6_replay_#{System.unique_integer([:positive])}.exs")

      File.write!(path, Replay.script(r, scenario))
      {out, code} = System.cmd("elixir", [path], stderr_to_stdout: true)
      File.rm(path)
      assert out =~ "c1: {:exit, :normal}"
      assert out =~ "NO VERDICT"
      assert code == 2
    end

    # (review round 7: a pass has no schedule to reproduce)
    test "a verdict needs a counterexample", %{r: r, scenario: scenario} do
      assert r.kind != :counterexample

      assert_raise ArgumentError, ~r/counterexample/, fn ->
        Replay.script(r, scenario, c1: {:exit, :normal})
      end
    end

    @tag :full
    test "an expectation for something that is not a client is refused", %{
      r: r,
      scenario: scenario
    } do
      cx = %{r | kind: :counterexample}
      assert_raise ArgumentError, fn -> Replay.script(cx, scenario, nobody: :waiting) end
      assert_raise ArgumentError, fn -> Replay.script(cx, scenario, c1: :finished) end
    end
  end
end
