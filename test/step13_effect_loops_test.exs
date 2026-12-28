defmodule GlaPlus.Step13EffectLoopsTest do
  @moduledoc """
  Loops whose body sends or calls: `Enum.each`, `Enum.reduce`, `Enum.map`,
  comprehensions. Every element is its own step, and the result must
  equal the BEAM's.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Loader}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag timeout: 600_000
  @compile {:no_warn_undefined, [Fix.FanoutClient, Fix.Hub, Fix.Peer]}

  setup_all do
    Loader.compile_file("test/fixtures/fanout.ex")
    :ok
  end

  defp model(fun, with_hub?) do
    peers = [{:pid, :pa}, {:pid, :pb}]

    r =
      Check.run(%{
        name: "effect_loop_#{fun}",
        files: ["test/fixtures/fanout.ex"],
        servers: [hub: {Fix.Hub, nil}, pa: {Fix.Peer, nil}, pb: {Fix.Peer, nil}],
        clients: [
          c1: {Fix.FanoutClient, fun, if(with_hub?, do: [{:pid, :hub} | peers], else: peers)}
        ],
        bounds: %{max_mailbox: 4, min_int: 0, max_int: 99},
        props: "scenarios/results_props.tla",
        observe: true
      })

    assert r.kind == :pass, Check.format(r)

    for obs <- r.terminals do
      ["ok", v] = Value.get(obs, {:mv, "c1"})
      Value.to_elixir(v)
    end
    |> Enum.sort()
  end

  defp beam(fun, with_hub?) do
    {:ok, hub} = GenServer.start_link(Fix.Hub, nil)
    {:ok, a} = GenServer.start_link(Fix.Peer, nil)
    {:ok, b} = GenServer.start_link(Fix.Peer, nil)
    result = apply(Fix.FanoutClient, fun, if(with_hub?, do: [hub, a, b], else: [a, b]))
    for p <- [hub, a, b], do: GenServer.stop(p)
    result
  end

  for {fun, with_hub?, what} <- [
        {:each, true, "Enum.each with a cast per element"},
        {:reduce, false, "Enum.reduce with a send per element keeps its accumulator"},
        {:collect, false, "a comprehension and Enum.map of calls return the replies in order"},
        {:captured, false, "local captures send once per element of a map and a list"},
        {:nested, false, "a loop in a loop, the effect inside a called function"}
      ] do
    if what not in ["a comprehension and Enum.map of calls return the replies in order"],
      do: @tag(:full)

    test what do
      assert model(unquote(fun), unquote(with_hub?)) == [beam(unquote(fun), unquote(with_hub?))]
    end
  end

  test "a broadcast in which each delivery may be lost has one outcome per subset" do
    assert model(:lossy, true) == [{[], []}, {[], [1]}, {[1], []}, {[1], [1]}]
  end
end
