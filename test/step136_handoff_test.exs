defmodule GlaPlus.Step136HandoffTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws}

  @tag :tlc
  @tag timeout: 180_000
  test "a terminating worker hands off only unfinished jobs" do
    law =
      Laws.clean_handoff(
        {Fix.Handoff, :accepted},
        {Fix.Handoff, :completed},
        {Fix.Handoff, :handed_on}
      )

    for mode <- [:ok, :drop, :duplicate] do
      r =
        Check.run(%{
          name: "handoff_#{mode}",
          files: ["test/fixtures/handoff.ex"],
          servers: [worker: {Fix.Handoff, {{:pid, :successor}, mode}}],
          clients: [
            client: {Fix.Handoff, :client, [{:pid, :worker}]},
            successor: {Fix.Handoff, :successor, []}
          ],
          finally: [law]
        })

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
