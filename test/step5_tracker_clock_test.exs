defmodule GlaPlus.Step5TrackerClockTest do
  @moduledoc """
  First unmodified upstream module: `Phoenix.Tracker.Clock` from
  phoenix_pubsub. It is pure, so every result can be compared with what
  the BEAM computes. Exercises closures, `Enum` over lists and maps,
  `Map.merge/3`, function captures and Elixir's own `Map` module.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Upstream}
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag :upstream
  @moduletag timeout: 900_000
  @compile {:no_warn_undefined, Phoenix.Tracker.Clock}

  @a {:a, 1}
  @b {:b, 1}
  @c {:c, 1}

  @contexts [
    %{},
    %{@a => 1},
    %{@a => 2},
    %{@a => 1, @b => 1},
    %{@a => 2, @b => 1},
    %{@a => 1, @b => 3},
    %{@a => 1, @b => 1, @c => 1}
  ]

  @clockset [{:n1, %{@a => 1, @b => 3}}, {:n2, %{@a => 2, @b => 1}}]

  @cases [
    dominates?: for(x <- @contexts, y <- Enum.take(@contexts, 5), do: [x, y]),
    dominates_or_equal?:
      for(x <- Enum.take(@contexts, 5), y <- Enum.take(@contexts, 5), do: [x, y]),
    upperbound: for(x <- Enum.drop(@contexts, 1), y <- Enum.take(@contexts, 4), do: [x, y]),
    lowerbound: for(x <- Enum.drop(@contexts, 1), y <- Enum.take(@contexts, 4), do: [x, y]),
    clockset_replicas: [[[]], [@clockset], [[{:n1, %{}}]]],
    filter_replicas: [[%{@a => 1, @b => 2}, [@a]], [%{@a => 1}, [@b, @c]], [%{}, [@a]]],
    replicas: [[%{@b => 1, @a => 2}], [%{}]],
    append_clock: [
      [[], {:n1, %{}}],
      [[], {:n1, %{@a => 1}}],
      [@clockset, {:n3, %{@a => 3, @b => 3}}],
      [@clockset, {:n3, %{@a => 1, @b => 1}}],
      [@clockset, {:n3, %{@a => 1, @b => 1, @c => 1}}],
      [@clockset, {:n3, %{@a => 2, @b => 2}}],
      [[{:n1, %{@a => 1}}], {:n2, %{@b => 1}}]
    ]
  ]

  setup_all do
    {:ok, ebin: Upstream.ebin(:phoenix_pubsub)}
  end

  for {fun, inputs} <- @cases,
      {chunk, n} <- inputs |> Enum.chunk_every(10) |> Enum.with_index() do
    test "Clock.#{fun}: BEAM and model agree (inputs #{n * 10 + 1}..#{n * 10 + length(chunk)})",
         %{ebin: ebin} do
      fun = unquote(fun)
      inputs = unquote(Macro.escape(chunk))

      clients =
        for {args, i} <- Enum.with_index(inputs, 1),
            do: {:"c#{i}", {Phoenix.Tracker.Clock, fun, args}}

      r =
        Check.run(%{
          name: "clock_#{fun |> to_string() |> String.replace("?", "")}_#{unquote(n)}",
          ebin: [ebin],
          modules: [Phoenix.Tracker.Clock],
          clients: clients,
          bounds: %{max_mailbox: 1, min_int: 0, max_int: 9},
          props: "scenarios/results_props.tla",
          allow_crash: true,
          observe: true
        })

      assert r.kind == :pass, Check.format(r)
      [obs] = r.terminals

      for {args, i} <- Enum.with_index(inputs, 1) do
        assert ["ok", v] = Value.get(obs, {:mv, "c#{i}"})

        assert Value.to_elixir(v) == apply(Phoenix.Tracker.Clock, fun, args),
               "Clock.#{fun}(#{Enum.map_join(args, ", ", &inspect/1)})"
      end
    end
  end
end
