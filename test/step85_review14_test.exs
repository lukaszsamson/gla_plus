defmodule GlaPlus.Step85Review14Test do
  @moduledoc """
  The fourteenth review (two reviewers, of steps 80 to 84), what held:

    * `:pg.which_groups/1` came back sorted; the BEAM gives the order of
      an ETS table of type set, so every order is explored;
    * a supervisor that gives up ends with `:shutdown`, which no check
      by name noticed (`:permanent_children_alive` and
      `:restart_intensity` look at living supervisors):
      `:supervisors_alive`;
    * `registered:` with a name that is no process of the scenario
      failed in TLC instead of in `Scenario.new/1`;
    * a process that waits for ever in a call nobody answers is reported
      as stuck: that is the verdict meant (two programs of the last
      review were listed as "stuck, not investigated").
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Fuzz}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 600_000

  defp run(name, client, opts \\ %{}) do
    Check.run(
      Map.merge(
        %{name: "review14_#{name}", files: ["test/fixtures/review14.ex"], clients: [c1: client]},
        opts
      )
    )
  end

  @tag :full
  test "which_groups/1 has no order: the BEAM's is one of the model's" do
    src = """
    isolated(fn ->
      {:ok, _} = :pg.start_link(:sc)
      for g <- [3, 2, 1], do: :pg.join(:sc, g, self())
      :pg.which_groups(:sc)
    end)
    """

    assert Fuzz.Proc.compare([src], race: true) == [:same]
  end

  test "a supervisor that gives up fails :supervisors_alive" do
    opts = %{
      clock: :quiet,
      allow_crash: true,
      bounds: %{max_spawns: 8, max_mailbox: 6, min_int: -100, max_int: 6000}
    }

    r = run("give_up", {Fix.Review14, :give_up, []}, Map.put(opts, :checks, [:supervisors_alive]))
    assert r.kind == :counterexample and r.property == "supervisors_alive", Check.format(r)

    # (what the BEAM does)
    task = Task.async(fn -> apply(Fix.Review14, :give_up, []) end)
    assert Task.await(task) == {:sup_exit, :shutdown}

    # (the other two look at living supervisors)
    checks = [:permanent_children_alive, :restart_intensity]
    r = run("give_up_others", {Fix.Review14, :give_up, []}, Map.put(opts, :checks, checks))
    assert r.property not in ["permanent_children_alive", "restart_intensity"], Check.format(r)
  end

  test "registered: takes the scenario's processes only" do
    assert_raise ArgumentError, ~r/registered: \[:gate\] are not processes of the scenario/, fn ->
      run("registered", {Fix.Review14, :register_gate, []}, %{registered: [:gate]})
    end

    r = run("registered_by_code", {Fix.Review14, :register_gate, []})
    assert r.kind == :pass, Check.format(r)
  end

  test "a call nobody answers leaves its caller stuck" do
    r =
      run("held", {Fix.Review14, :held_call, [{:pid, :srv}]}, %{
        servers: [srv: {Fix.Review14.Held, []}]
      })

    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
  end
end
