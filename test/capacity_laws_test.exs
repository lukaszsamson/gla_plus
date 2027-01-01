defmodule GlaPlus.CapacityLawsTest do
  use ExUnit.Case, async: false
  alias Fix.{Exclusive, WaiterRelease}
  alias GlaPlus.{Check, Laws, Loader}

  @exclusive "test/fixtures/exclusive_execution.ex"
  @waiter "test/fixtures/waiter_release.ex"
  @moduletag timeout: 120_000
  @compile {:no_warn_undefined, [Exclusive, WaiterRelease]}

  def records(view), do: view.records
  def outcomes(view), do: view.outcomes

  defp holds?({module, fun, args}, view), do: apply(module, fun, [view | args])

  defp rejects(fun, args), do: assert_raise(ArgumentError, fn -> apply(Laws, fun, args) end)

  test "repetitions use up capacity and malformed observers cannot pass" do
    active = {__MODULE__, :records}
    assert holds?(Laws.bounded_concurrency(active, 0), %{records: []})
    assert holds?(Laws.bounded_concurrency(active, 2), %{records: [:a, :a]})
    refute holds?(Laws.bounded_concurrency(active, 2), %{records: [:a, :b, :a]})

    for limit <- [-1, 1.5, :all],
        do: assert_raise(ArgumentError, fn -> Laws.bounded_concurrency(active, limit) end)

    rejects(:bounded_concurrency, [:bad, 2])

    assert_raise ErlangError, fn ->
      holds?(Laws.bounded_concurrency(active, 2), %{records: nil})
    end
  end

  test "outcomes match attempts once, in any order, including death and cancellation" do
    law = Laws.waiters_released({__MODULE__, :records}, {__MODULE__, :outcomes})
    assert holds?(law, %{records: [:a, :b, :c], outcomes: [c: :died, a: :reply, b: :cancelled]})
    refute holds?(law, %{records: [:a, :a], outcomes: [a: :died, a: :reply]})

    for outcomes <- [
          [],
          [b: :reply],
          [a: :timeout],
          [a: :reply, a: :cancelled],
          [a: :died, b: :reply]
        ] do
      refute holds?(law, %{records: [:a], outcomes: outcomes})
    end

    rejects(:waiters_released, [{__MODULE__, :records}, :bad])
  end

  defp check(scenario, failure) do
    r = Check.run(scenario)

    if failure do
      assert {r.kind, r.property} == {:counterexample, "GlaPlus.Laws.Distributed." <> failure},
             Check.format(r)
    else
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end

  @tag :full
  @tag :tlc
  test "two borrowers overlap only if admission skips the capacity check" do
    for {enforce, clients, failure} <- [
          {false, [:alice, :bob], "bounded_concurrency/3"},
          {true, [:alice, :bob], nil},
          {false, [:alice], nil}
        ] do
      check(
        %{
          name: "bounded_#{enforce}_#{length(clients)}",
          files: [@exclusive],
          servers: [ledger: {Exclusive, []}],
          clients:
            for(name <- clients, do: {name, {Exclusive, :run, [{:pid, :ledger}, :slot, enforce]}}),
          invariants: [Laws.bounded_concurrency({Exclusive, :active}, 1)],
          cover: [busy: {Exclusive, :busy}],
          finally: [{Exclusive, :idle}]
        },
        failure
      )
    end
  end

  @tag :full
  @tag :tlc
  test "opening between the read and subscription strands a waiter unless admission rechecks" do
    gate = {:pid, :gate}

    concurrent = [
      reader: {WaiterRelease, :subscribe, [gate]},
      writer: {WaiterRelease, :open, [gate]}
    ]

    serial = [reader: {WaiterRelease, :serial, [gate]}]

    for {recheck, clients, failure} <- [
          {false, concurrent, "waiters_released/3"},
          {true, concurrent, nil},
          {false, serial, nil}
        ] do
      check(
        %{
          name: "waiters_#{recheck}_#{length(clients)}",
          files: [@waiter],
          servers: [gate: {WaiterRelease, recheck}],
          clients: clients,
          keep_alive: [:reader],
          cover: [waiting: {WaiterRelease, :queued}],
          finally: [Laws.waiters_released({WaiterRelease, :requests}, {WaiterRelease, :outcomes})]
        },
        failure
      )
    end
  end

  test "BEAM admits the second borrower while the first holds the slot only on the broken server" do
    Loader.compile_file(@exclusive)

    for enforce <- [false, true] do
      {:ok, ledger} = GenServer.start_link(Exclusive, [])
      :ok = GenServer.call(ledger, {:enter, :slot, enforce})

      assert Task.await(Task.async(fn -> GenServer.call(ledger, {:enter, :slot, enforce}) end)) ==
               if(enforce, do: :busy, else: :ok)

      view = %{state: %{ledger: :sys.get_state(ledger)}}
      assert holds?(Laws.bounded_concurrency({Exclusive, :active}, 1), view) == enforce
      :ok = GenServer.stop(ledger)
    end
  end

  test "BEAM confirms the missed notification with the opening held between read and subscription" do
    Loader.compile_file(@waiter)

    for recheck <- [false, true] do
      {:ok, gate} = GenServer.start_link(WaiterRelease, recheck)
      false = GenServer.call(gate, :ready)
      :ok = Task.await(Task.async(fn -> WaiterRelease.open(gate) end))
      :ok = GenServer.call(gate, :subscribe)

      # the law of the model, on what this reader has in its mailbox
      {:messages, messages} = Process.info(self(), :messages)
      law = Laws.waiters_released({WaiterRelease, :requests}, {WaiterRelease, :outcomes})
      assert holds?(law, %{messages: %{reader: messages}}) == recheck
      if recheck, do: assert_received(:ready), else: refute_received(:ready)
      :ok = GenServer.stop(gate)
    end
  end
end
