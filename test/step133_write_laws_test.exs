defmodule GlaPlus.Step133WriteLawsTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws}
  alias GlaPlus.Laws.Distributed
  alias Fix.WriteLaws

  def entries(view), do: view.entries
  def requests(view), do: view.requests

  test "retries, missing writes and stale tokens" do
    effects = {__MODULE__, :entries}
    requests = {__MODULE__, :requests}
    v = %{entries: [:a, :a], requests: [:a, :b, :a]}
    assert Distributed.at_most_once(v, effects, requests)
    refute Distributed.at_most_once_per_request(v, effects, requests)
    refute Distributed.at_most_once_per_request(%{v | entries: [:other]}, effects, requests)
    assert Distributed.at_most_once_per_request(%{v | entries: [:a]}, effects, requests)
    refute Distributed.acknowledged_writes_survive(v, requests, effects)
    assert Distributed.acknowledged_writes_survive(%{v | entries: [:b, :a]}, requests, effects)
    assert Distributed.fenced_writes(%{entries: [{1, 1}, {3, 2}]}, effects)
    refute Distributed.fenced_writes(%{entries: [{1, 2}]}, effects)

    assert_raise ErlangError, ~r/bad_fenced_write/, fn ->
      Distributed.fenced_writes(%{entries: [{:old, 1}]}, effects)
    end
  end

  test "fenced_writes trusts the recorded fence; fenced_in_order needs none" do
    effects = {__MODULE__, :entries}
    # token 2 accepted, then the stale token 1, each recorded with a
    # fence it meets: the weak law passes, the order law does not
    stale = %{entries: [{2, 0}, {1, 0}]}
    assert Distributed.fenced_writes(stale, effects)
    refute Distributed.fenced_in_order(%{entries: [{:a, 2}, {:a, 1}]}, effects)
    # equal tokens (one owner writing twice) and independent resources
    assert Distributed.fenced_in_order(%{entries: [{:a, 1}, {:a, 1}, {:a, 3}]}, effects)
    assert Distributed.fenced_in_order(%{entries: [{:a, 2}, {:b, 1}, {:a, 2}]}, effects)
    refute Distributed.fenced_in_order(%{entries: [{:a, 2}, {:b, 1}, {:b, 0}]}, effects)
    # resources are terms: {:doc, 1} and {:doc, 2} are two resources
    assert Distributed.fenced_in_order(%{entries: [{{:doc, 1}, 5}, {{:doc, 2}, 1}]}, effects)
    assert Distributed.fenced_in_order(%{entries: []}, effects)

    assert_raise ErlangError, ~r/bad_fenced_write/, fn ->
      Distributed.fenced_in_order(%{entries: [{:a, :new}]}, effects)
    end

    assert_raise ErlangError, ~r/bad_fenced_write/, fn ->
      Distributed.fenced_in_order(%{entries: [{:a, 1, 0}]}, effects)
    end
  end

  defp check(name, scenario) do
    Check.run(Map.merge(%{name: name, files: ["test/fixtures/write_laws.ex"]}, scenario))
  end

  defp assert_fails(r, law) do
    assert r.kind == :counterexample and r.property == "GlaPlus.Laws.Distributed." <> law,
           Check.format(r)
  end

  defp assert_holds(r), do: assert(r.kind == :pass and r.exhaustive, Check.format(r))

  @tag :tlc
  @tag timeout: 300_000
  @tag :full
  test "a caller that asks again after a timeout: applied twice unless the ledger knows the id" do
    law = Laws.at_most_once_per_request({WriteLaws, :applied}, {WriteLaws, :sent})

    results =
      for mode <- [:each, :dedupe] do
        r =
          check("write_law_retry_#{mode}", %{
            servers: [ledger: {WriteLaws.Ledger, mode}],
            clients: [client: {WriteLaws, :retrying_client, [{:pid, :ledger}, [:r1, :r2]]}],
            bounds: %{max_call_timeouts: 2},
            finally: [law],
            cover_finally: [{WriteLaws, :retried}]
          })

        IO.puts("retry #{mode}: #{r.kind}, #{r.stats[:distinct]} states")
        {mode, r}
      end

    assert_fails(results[:each], "at_most_once_per_request/3")
    assert_holds(results[:dedupe])
  end

  @tag :tlc
  @tag timeout: 300_000
  test "an acknowledgement before the write is durable is lost when the server is killed" do
    law = Laws.acknowledged_writes_survive({WriteLaws, :acknowledged}, {WriteLaws, :recovered})

    results =
      for mode <- [:ack_first, :store_first] do
        r =
          check("write_law_durable_#{mode}", %{
            clients: [writer: {WriteLaws, :crash_and_recover, [mode]}],
            bounds: %{max_spawns: 4},
            # the first server (the second process started) is killed
            expect_exit: [spawned2: :killed],
            finally: [law],
            cover_finally: [{WriteLaws, :was_acknowledged}]
          })

        IO.puts("durable #{mode}: #{r.kind}, #{r.stats[:distinct]} states")
        {mode, r}
      end

    assert_fails(results[:ack_first], "acknowledged_writes_survive/3")
    assert_holds(results[:store_first])
  end

  @tag :tlc
  @tag timeout: 300_000
  @tag :full
  test "a stale owner writes after the new one: only a checking store refuses it" do
    weak = Laws.fenced_writes({WriteLaws, :accepted})
    strong = Laws.fenced_in_order({WriteLaws, :tokens})

    run = fn mode, laws ->
      r =
        check("write_law_fence_#{mode}_#{length(laws)}", %{
          servers: [lock: {WriteLaws.Lock, nil}, store: {WriteLaws.Store, mode}],
          clients: [
            alice: {WriteLaws, :owner, [{:pid, :lock}, {:pid, :store}, :doc]},
            bob: {WriteLaws, :owner, [{:pid, :lock}, {:pid, :store}, :doc]}
          ],
          finally: laws
        })

      IO.puts(
        "fence #{mode} #{inspect(Enum.map(laws, &elem(&1, 1)))}: #{r.kind}, #{r.stats[:distinct]} states"
      )

      r
    end

    # the store keeps the fence and does not enforce it: both laws see it
    assert_fails(run.(:unchecked, [weak]), "fenced_writes/2")
    assert_fails(run.(:unchecked, [strong]), "fenced_in_order/2")
    # the store records the writer's token as the fence: the weak law,
    # which trusts that record, passes; the order of the tokens does not
    assert_holds(run.(:trusting, [weak]))
    assert_fails(run.(:trusting, [strong]), "fenced_in_order/2")
    assert_holds(run.(:checked, [weak, strong]))
  end
end
