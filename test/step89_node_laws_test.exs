defmodule GlaPlus.Step89NodeLawsTest do
  @moduledoc """
  Laws of a program on two nodes, as properties of the scenario's own
  processes (a property of `:global` or `:pg` themselves is a matter of
  the comparison with real nodes, steps 83 and 88).

  A resource under a `:global` lock, one user on each node, one attempt
  each (`set_lock/3` with no retries on every node in sight):

    * connected, the two are never in at once, under every schedule; an
      attempt that got one node and not the other gives that one back
      (`:no_leftover_locks` when both were refused);
    * after a partition both are in: each sees only its own node. The
      invariant fails, and it fails "while connected" too: the nodes can
      find each other again with both still in. A lock taken on the
      nodes in sight is exclusive only as long as no node was out of
      sight;
    * a user that leaves without `del_lock/2` fails
      `:no_leftover_locks`.

  The view of a property has `connected` for this.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000

  defp run(name, mode, clients, opts) do
    Check.run(
      Map.merge(
        %{
          name: "lock_law_#{name}",
          files: ["test/fixtures/lock_law.ex"],
          nodes: [left: [:ua, :ca], right: [:ub, :cb]],
          servers: [ua: {Fix.LockLaw.User, mode}, ub: {Fix.LockLaw.User, mode}],
          clients: clients,
          invariants: [{Fix.LockLaw, :exclusive}]
        },
        Map.new(opts)
      )
    )
  end

  defp both(fun),
    do: [ca: {Fix.LockLaw, fun, [{:pid, :ua}]}, cb: {Fix.LockLaw, fun, [{:pid, :ub}]}]

  test "connected: never both in, and a refused attempt holds nothing" do
    r = run("connected", :careful, both(:enter), [])
    assert r.kind == :pass and r.exhaustive, Check.format(r)

    r = run("used", :careful, both(:use), checks: [:no_leftover_locks])
    assert r.kind == :pass and r.exhaustive, Check.format(r)
  end

  test "after a partition both are in, also once the nodes are connected again" do
    clients = [
      ca: {Fix.LockLaw, :apart, [{:pid, :ua}, {:pid, :ub}]},
      cb: {Fix.LockLaw, :enter, [{:pid, :ub}]}
    ]

    r = run("apart", :careful, clients, [])
    assert r.kind == :counterexample and r.property =~ "exclusive/1", Check.format(r)

    r =
      run("apart_connected", :careful, clients,
        invariants: [{Fix.LockLaw, :exclusive_while_connected}]
      )

    assert r.kind == :counterexample and r.property =~ "exclusive_while_connected/1",
           Check.format(r)
  end

  test "a lock that is not given back is left over" do
    r = run("forgetful", :forgetful, both(:use), checks: [:no_leftover_locks])
    assert r.kind == :counterexample and r.property == "no_leftover_locks", Check.format(r)
  end
end
