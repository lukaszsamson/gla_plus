defmodule GlaPlus.Step194RemoteStopAndReplyTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, TwoNodes}

  @moduletag :tlc
  @moduletag :full
  @moduletag timeout: 600_000
  @fixture "test/fixtures/remote_stop_and_reply.ex"

  @tag :tmp_dir
  test "a gen_statem without terminate/3 replies before its remote caller sees it die", %{
    tmp_dir: dir
  } do
    :ok = TwoNodes.compile(dir, [@fixture])
    expected = {{:ok, :bye}, {:ok, :normal}}
    assert RealRuns.two(dir, Fix.RemoteStopAndReply, :ask, :serve) == expected

    r =
      Check.run(%{
        name: "remote_stop_and_reply",
        files: [@fixture],
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.RemoteStopAndReply, :ask, [{:pid, :bob}]},
          bob: {Fix.RemoteStopAndReply, :serve, [{:pid, :alice}]}
        ],
        keep_alive: [:alice, :bob],
        checks: [:one_outcome],
        bounds: %{max_spawns: 1}
      })

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert Enum.uniq(for t <- r.terminals, do: {t.alice, t.bob}) == [expected]
  end
end
