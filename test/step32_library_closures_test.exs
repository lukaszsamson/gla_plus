defmodule GlaPlus.Step32LibraryClosuresTest do
  @moduledoc """
  A closure with effects handed to a library function (`Enum.map/2` with
  the closure in a variable, `Enum.filter/2`, `:lists.map/2`, a recursive
  function of the application): the function runs as process code, from
  its own source, so every effect of the closure is a step. Compared with
  the BEAM.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value
  alias Fix.{Hof, TryFx}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, [Hof, TryFx]}

  setup_all do
    Loader.compile_file("test/fixtures/tryfx.ex")
    :ok
  end

  defp run(name, clients) do
    r =
      Check.run(%{
        name: "hof_#{name}",
        files: ["test/fixtures/tryfx.ex"],
        clients: clients,
        bounds: %{max_mailbox: 6, min_int: 0, max_int: 50, max_timer_fires: 0},
        props: "scenarios/results_props.tla",
        observe: true
      })

    results =
      for obs <- r.terminals || [] do
        for {c, _} <- clients do
          case Value.get(obs, {:mv, "#{c}"}) do
            ["ok", v] -> Value.to_elixir(v)
            ["exit", _] -> :exit
          end
        end
      end

    {r, Enum.sort(results)}
  end

  # what the function returns on the BEAM, and the notes its closure sent
  defp beam(fun, args) do
    me = self()
    value = apply(Hof, fun, [me | args])
    {value, flush()}
  end

  defp flush do
    receive do
      {:note, x} -> [x | flush()]
    after
      0 -> []
    end
  end

  for {fun, args} <- [
        map: [[1, 2, 3]],
        each: [[1, 2]],
        reduce: [[1, 2, 3]],
        erl_map: [[4, 5]],
        over_map: [],
        flat: [[1, 2]],
        own: [[7, 8]]
      ] do
    if fun not in [:own], do: @tag(:full)

    test "#{fun}: one step per effect, in order" do
      fun = unquote(fun)
      args = unquote(Macro.escape(args))
      {value, notes} = beam(fun, args)

      {r, results} =
        run(fun,
          c1: {Hof, fun, [{:pid, :c2} | args]},
          c2: {TryFx, :notes, [length(notes), []]}
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[value, notes]]
    end
  end

  for {fun, value} <- [filter: [2, 4], find: 2, any: true] do
    if fun not in [:find], do: @tag(:full)

    test "#{fun}: the closure sends and waits for an answer at every element" do
      fun = unquote(fun)
      value = unquote(Macro.escape(value))
      asks = %{filter: 4, find: 2, any: 2}[fun]

      {r, results} =
        run(fun, c1: {Hof, fun, [{:pid, :c2}, [1, 2, 3, 4]]}, c2: {Hof, :answer_even, [asks]})

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert results == [[value, :done]]

      peer = spawn(fn -> Hof.answer_even(asks) end)
      assert apply(Hof, fun, [peer, [1, 2, 3, 4]]) == value
    end
  end

  @tag :full
  test "a closure without effects through the same call sites" do
    {r, results} = run("quiet", c1: {Hof, :quiet, [[1, 2]]})
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert results == [[Hof.quiet([1, 2])]]
  end

  test "two processes in Enum.map at the same time: every interleaving of their sends" do
    {r, results} =
      run("race",
        c1: {Hof, :racer, [{:pid, :c3}, :a]},
        c2: {Hof, :racer, [{:pid, :c3}, :b]},
        c3: {TryFx, :notes, [4, []]}
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)
    orders = for [_, _, notes] <- results, do: notes
    # 4 sends, each process's own in order: 6 interleavings
    assert length(Enum.uniq(orders)) == 6
    assert [{:a, 1}, {:b, 1}, {:a, 2}, {:b, 2}] in orders
  end
end
