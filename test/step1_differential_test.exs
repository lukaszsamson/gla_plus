defmodule GlaPlus.Step1DifferentialTest do
  @moduledoc """
  HLD 7c: for pure code, what the BEAM computes must equal what the compiled
  TLA+ evaluates to. Each input runs as its own client; the terminal state
  shows every client's return value or exit reason.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag timeout: 600_000
  @compile {:no_warn_undefined, Fix.Pure}

  @cases [
    classify: [[5], [1], [{:pair, 1, 2}], [[7, 8]], [:x], [{:pair, :a, 2}]],
    arith: [[3, 1], [1, 4], [0, 0], [:a, 1]],
    nested: [[{:ok, {:val, 1}}], [{:ok, {:val, 3}}], [{:ok, 7}], [:error], [:nope]],
    crash: [[1], [:a]],
    badmatch: [[{:ok, 3}], [:error]],
    guard_error: [[[1, 2]], [[2]], [5]],
    maps: [[%{a: 1}], [%{c: 3}], [:not_a_map]],
    div_rem: [[7, 2], [-7, 2], [1, 0]],
    helper_chain: [[3]]
  ]

  setup_all do
    Loader.compile_file("test/fixtures/pure.ex")
    :ok
  end

  # What the BEAM does, in the shape the model reports it.
  defp beam(fun, args) do
    {:ok, apply(Fix.Pure, fun, args)}
  rescue
    # (a process that an error ends has the reason {Reason, Stacktrace};
    # the model's stacktrace is the empty list)
    _ in [ArithmeticError] -> {:exit, {:badarith, []}}
    _ in [FunctionClauseError] -> {:exit, {:function_clause, []}}
    # (with the value that did not match, since the generator of programs
    # found the model raising these without it)
    e in [CaseClauseError] -> {:exit, {{:case_clause, e.term}, []}}
    e in [MatchError] -> {:exit, {{:badmatch, e.term}, []}}
    e in [BadMapError] -> {:exit, {{:badmap, e.term}, []}}
    e in [KeyError] -> {:exit, {{:badkey, e.key}, []}}
  end

  for {fun, inputs} <- @cases do
    if fun not in [:guard_error], do: @tag(:full)

    test "#{fun}: BEAM and model agree on #{length(inputs)} inputs" do
      fun = unquote(fun)
      inputs = unquote(Macro.escape(inputs))
      clients = for {args, i} <- Enum.with_index(inputs, 1), do: {:"c#{i}", {Fix.Pure, fun, args}}

      r =
        Check.run(%{
          name: "diff_#{fun}",
          files: ["test/fixtures/pure.ex"],
          clients: clients,
          bounds: %{max_mailbox: 1, min_int: -20, max_int: 20},
          props: "scenarios/results_props.tla",
          allow_crash: true,
          observe: true
        })

      # exits are allowed here, so a run only "fails" the success probe
      assert r.kind in [:pass, :inconclusive], Check.format(r)
      assert r.kind == :pass or r.reason =~ "vacuous"
      [obs] = r.terminals

      for {args, i} <- Enum.with_index(inputs, 1) do
        model =
          case Value.get(obs, {:mv, "c#{i}"}) do
            ["ok", v] -> {:ok, Value.to_elixir(v)}
            ["exit", v] -> {:exit, Value.to_elixir(v)}
          end

        assert model == beam(fun, args), "#{fun}(#{Enum.map_join(args, ", ", &inspect/1)})"
      end
    end
  end
end
