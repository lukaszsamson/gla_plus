defmodule GlaPlus.Step136HandoffTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws}
  alias GlaPlus.Laws.Distributed

  def accepted(view), do: view.accepted
  def completed(view), do: view.completed
  def handed_on(view), do: view.handed_on

  defp clean?(accepted, completed, handed_on) do
    Distributed.clean_handoff(
      %{accepted: accepted, completed: completed, handed_on: handed_on},
      {__MODULE__, :accepted},
      {__MODULE__, :completed},
      {__MODULE__, :handed_on}
    )
  end

  test "each accepted id once, across the completions and the handoffs" do
    assert clean?([:a, :b], [:a], [:b])
    refute clean?([:a, :b], [:a], [])
    refute clean?([:a, :b], [:a], [:a, :b])
    refute clean?([:a], [:a], [:c])
    # what it does not see: a repeated acceptance counts once, and
    # nothing says that the successor does the work it was handed
    assert clean?([:a, :a], [:a], [])
  end

  @tag :tlc
  @tag timeout: 300_000
  test "a worker stopped while it works: a job lost, or done and handed on as well" do
    law =
      Laws.clean_handoff(
        {Fix.Handoff, :accepted},
        {Fix.Handoff, :completed},
        {Fix.Handoff, :handed_on}
      )

    modes = [:ok, :drop, :duplicate]

    scenarios =
      for mode <- modes do
        %{
          name: "handoff_#{mode}",
          files: ["test/fixtures/handoff.ex"],
          servers: [
            sink: {Fix.Handoff.Log, nil},
            successor: {Fix.Handoff.Log, nil},
            worker: {Fix.Handoff, {mode, {:pid, :sink}, {:pid, :successor}}}
          ],
          clients: [
            client: {Fix.Handoff, :client, [{:pid, :worker}, [:a, :b]]},
            stopper: {Fix.Handoff, :stopper, [{:pid, :worker}]}
          ],
          finally: [law],
          cover_finally: [{Fix.Handoff, :handed_some}]
        }
      end

    results = Check.run_many(scenarios)
    assert length(results) == length(modes)

    for {mode, r} <- Enum.zip(modes, results) do
      IO.puts("handoff #{mode}: #{r.kind}, #{r.stats[:distinct]} states")

      if mode == :ok do
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      else
        assert r.kind == :counterexample and
                 r.property == "GlaPlus.Laws.Distributed.clean_handoff/4",
               Check.format(r)
      end
    end
  end
end
