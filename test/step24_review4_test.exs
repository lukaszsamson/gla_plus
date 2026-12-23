defmodule GlaPlus.Step24Review4Test do
  @moduledoc """
  Regression tests for the fourth review round: a timer cut that happened
  before the end of a run, the answer to an asynchronous cancel_timer,
  shared tables used several times in one step, whereis/1, and exits a
  scenario expects.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Fix.R4, Fix.R4.Srv]}

  setup_all do
    Loader.compile_file("test/fixtures/review4.ex")
    :ok
  end

  defp run(name, opts) do
    Check.run(
      Map.merge(
        %{
          name: "r4_#{name}",
          files: ["test/fixtures/review4.ex"],
          bounds: %{max_mailbox: 4, min_int: 0, max_int: 2000, max_timer_fires: 1},
          props: "scenarios/results_props.tla",
          observe: true
        },
        Map.new(opts)
      )
    )
  end

  defp results(r, clients) do
    for obs <- r.terminals do
      for c <- clients do
        case Value.get(obs, {:mv, "#{c}"}) do
          ["ok", v] -> Value.to_elixir(v)
          ["exit", _] -> :exit
        end
      end
    end
    |> Enum.sort()
  end

  describe "a timer that is cancelled after the budget stopped it from firing" do
    @tag :full
    test "with no firing allowed the pass is not called exhaustive" do
      r =
        run("cancel0", clients: [c1: {Fix.R4, :start_cancel, []}], bounds: %{max_timer_fires: 0})

      assert r.kind == :pass, Check.format(r)
      refute r.exhaustive
      assert hd(r.limits) =~ "timers never fire"
    end

    @tag :full
    test "with one firing allowed the crash is found" do
      r = run("cancel1", clients: [c1: {Fix.R4, :start_cancel, []}])
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "NoCrash"
    end
  end

  describe "cancel_timer(ref, async: true)" do
    @tag :full
    test "answers with {:cancel_timer, ref, result}, as on the BEAM" do
      assert Fix.R4.cancel_async() == :cancelled
      r = run("async", clients: [c1: {Fix.R4, :cancel_async, []}])
      assert r.kind == :pass, Check.format(r)
      # the timer may also fire before the request is handled
      assert results(r, [:c1]) == [[:cancelled], [:fired]]
    end

    @tag :full
    test "answers false when there is no such timer" do
      assert Fix.R4.cancel_async_nothing() == false
      r = run("async_none", clients: [c1: {Fix.R4, :cancel_async_nothing, []}])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results(r, [:c1]) == [[false]]
    end
  end

  describe "two writers on a shared table, read and write inside try" do
    defp bump(how) do
      run("bump_#{how}",
        clients: [
          c1: {Fix.R4, :bump_owner, [{:pid, :c2}, how]},
          c2: {Fix.R4, :bump_other, [{:pid, :c1}, how]}
        ],
        shared_ets: true
      )
    end

    @tag :full
    test "read in the protected part, write in else: the lost update is found" do
      r = bump(:try_else)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results(r, [:c1, :c2]) == [[1, :ok], [2, :ok]]
    end

    # since step 16 the protected part is cut into steps like other code
    @tag :full
    test "both in the protected part: the lost update is found" do
      r = bump(:in_try)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results(r, [:c1, :c2]) == [[1, :ok], [2, :ok]]
    end

    # since step 23 a closure with effects handed to a library function
    # runs as process code too (step32_library_closures_test.exs)
    test "both inside a closure that a library loop calls: the lost update is found" do
      r = bump(:in_fun)
      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results(r, [:c1, :c2]) == [[1, :ok], [2, :ok]]
    end
  end

  @tag :full
  test "whereis: undefined or nil, badarg for a pid, and no name after death" do
    r =
      run("whereis",
        servers: [regsrv: {Fix.R4.Srv, nil}],
        registered: [:regsrv],
        clients: [c1: {Fix.R4, :whereis, [{:pid, :regsrv}]}]
      )

    assert r.kind == :pass, Check.format(r)
    assert results(r, [:c1]) == [[{{true, true, :undefined, nil, :badarg}, nil, :undefined}]]

    {:ok, srv} = GenServer.start(Fix.R4.Srv, nil, name: :regsrv)
    assert Fix.R4.whereis(srv) == {{true, true, :undefined, nil, :badarg}, nil, :undefined}
  end

  describe "expect_exit" do
    @tag :full
    test "an exit the scenario expects is neither a crash nor an unfinished run" do
      r = run("leave", clients: [c1: {Fix.R4, :leave, [:boom]}], expect_exit: [c1: :boom])
      assert r.kind == :pass, Check.format(r)
    end

    test "another reason is still a crash" do
      r = run("leave2", clients: [c1: {Fix.R4, :leave, [:bang]}], expect_exit: [c1: :boom])
      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "NoCrash"
    end
  end
end
