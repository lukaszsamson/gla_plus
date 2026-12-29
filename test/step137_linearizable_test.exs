defmodule GlaPlus.Step137LinearizableTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Laws}
  alias GlaPlus.Laws.Distributed

  def history(ops), do: ops
  def step(_, {:put, value}), do: {:ok, value}
  def step(value, :read), do: {value, value}

  defp valid?(ops),
    do: Distributed.linearizable(ops, {__MODULE__, :history}, 0, {__MODULE__, :step})

  test "an overlapping write can go first even if it is listed second" do
    assert valid?([{1, 4, {:put, 1}, :ok}, {2, 3, {:put, 2}, :ok}, {5, 6, :read, 1}])
    refute valid?([{1, 2, {:put, 1}, :ok}, {3, 4, {:put, 2}, :ok}, {5, 6, :read, 1}])
  end

  test "bad histories cannot silently pass" do
    assert_raise ErlangError, fn -> valid?([{2, 1, :read, 0}]) end
    assert_raise ErlangError, fn -> valid?([{1, 2, :read, 0}, {2, 3, :read, 0}]) end
    assert_raise ErlangError, fn -> valid?(for i <- 1..5, do: {i, i + 5, :read, 0}) end
  end

  test "a put that timed out: left out it rejects a correct read, pending it may or may not apply" do
    # the put timed out but was applied: without it the read of 1 is
    # rejected against the initial 0
    refute valid?([{3, 4, :read, 1}])
    assert valid?([{1, :pending, {:put, 1}}, {3, 4, :read, 1}])
    assert valid?([{1, :pending, {:put, 1}}, {3, 4, :read, 0}])
    # a pending put takes effect after its start, not before
    refute valid?([{1, 2, :read, 1}, {3, :pending, {:put, 1}}])
    # once a read has seen it, a later read cannot miss it
    refute valid?([{1, :pending, {:put, 1}}, {3, 4, :read, 1}, {5, 6, :read, 0}])
    assert valid?([{1, :pending, {:put, 1}}, {3, 4, :read, 0}, {5, 6, :read, 1}])
    assert valid?([{1, :pending, {:put, 1}}, {2, :pending, {:put, 2}}])
    assert_raise ErlangError, fn -> valid?([{1, :pending, :read}, {1, 2, :read, 0}]) end
    assert_raise ErlangError, fn -> valid?([{:x, :pending, :read}]) end
  end

  # A brute-force reference: some subset of the pending operations and
  # some order of it with the completed ones in which no operation goes
  # before one that finished before it started, and every completed
  # reply is the step's.
  defp brute?(ops) do
    {pending, done} = Enum.split_with(ops, &match?({_, :pending, _}, &1))

    Enum.any?(subsets(pending), fn chosen ->
      Enum.any?(permutations(done ++ chosen), fn order -> in_time?(order) and replies?(order) end)
    end)
  end

  defp subsets([]), do: [[]]
  defp subsets([x | rest]), do: for(s <- subsets(rest), y <- [[x | s], s], do: y)

  defp permutations([]), do: [[]]
  defp permutations(list), do: for(x <- list, p <- permutations(list -- [x]), do: [x | p])

  defp finish({_, :pending, _}), do: :infinity
  defp finish({_, f, _, _}), do: f

  defp in_time?(order) do
    indexed = Enum.with_index(order)

    for {a, i} <- indexed, {b, j} <- indexed, i < j, reduce: true do
      ok -> ok and not (finish(b) != :infinity and finish(b) < elem(a, 0))
    end
  end

  defp replies?(order) do
    Enum.reduce_while(order, 0, fn op, state ->
      {reply, next} = step(state, request(op))

      case op do
        {_, :pending, _} -> {:cont, next}
        {_, _, _, ^reply} -> {:cont, next}
        _ -> {:halt, :bad}
      end
    end) != :bad
  end

  defp request({_, :pending, request}), do: request
  defp request({_, _, request, _}), do: request

  defp random_history do
    n = :rand.uniform(4)
    positions = Enum.shuffle(1..(2 * n)) |> Enum.chunk_every(2) |> Enum.map(&Enum.sort/1)

    for [start, finish] <- positions do
      request = Enum.random([{:put, 1}, {:put, 2}, :read])
      reply = if request == :read, do: Enum.random([0, 1, 2]), else: :ok

      if :rand.uniform(3) == 1,
        do: {start, :pending, request},
        else: {start, finish, request, reply}
    end
  end

  test "agrees with a brute-force search on random histories with pending operations" do
    :rand.seed(:exsss, {7, 13, 137})

    {agree, passed} =
      Enum.reduce(1..40_000, {0, 0}, fn _, {agree, passed} ->
        ops = random_history()
        expected = brute?(ops)
        assert valid?(ops) == expected, "disagree on #{inspect(ops)}: brute force #{expected}"
        {agree + 1, passed + if(expected, do: 1, else: 0)}
      end)

    IO.puts("linearizable vs brute force: #{agree} histories agree, #{passed} linearizable")
    assert passed > 5_000 and agree - passed > 5_000
  end

  @tag :tlc
  @tag timeout: 240_000
  test "a put that timed out and was applied: rejected when left out, accepted as pending" do
    for record <- [:omit, :pending] do
      r =
        Check.run(%{
          name: "linearizable_timed_#{record}",
          files: ["test/fixtures/linearizable.ex"],
          clients: [runner: {Fix.Linearizable, :timed, [record]}],
          bounds: %{max_call_timeouts: 1},
          finally: [Laws.linearizable({Fix.Linearizable, :history}, 0, {Fix.Linearizable, :step})],
          cover_finally: if(record == :pending, do: [{Fix.Linearizable, :applied_late}], else: [])
        })

      IO.puts("linearizable timed #{record}: #{r.kind}, #{r.stats[:distinct]} states")

      if record == :pending do
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      else
        assert r.kind == :counterexample and
                 r.property == "GlaPlus.Laws.Distributed.linearizable/4",
               Check.format(r)
      end
    end
  end

  @tag :tlc
  @tag timeout: 240_000
  @tag :full
  test "two clients compete for a counter, a registry key or one pool slot" do
    modes = [:registry, :pool, :leaky, :split, :atomic]

    [registry | counters] =
      for mode <- modes do
        {runner, initial} =
          if mode == :registry,
            do: {{Fix.Linearizable, :registry, []}, nil},
            else: {{Fix.Linearizable, :run, [mode]}, 0}

        %{
          name: "linearizable_#{mode}",
          files: ["test/fixtures/linearizable.ex"],
          clients: [runner: runner],
          finally: [
            Laws.linearizable({Fix.Linearizable, :history}, initial, {Fix.Linearizable, :step})
          ]
        }
      end

    results = [Check.run(registry) | Check.run_many(counters)]
    assert length(results) == length(modes)

    for {mode, r} <- Enum.zip(modes, results) do
      if mode in [:registry, :pool, :atomic] do
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      else
        assert r.kind == :counterexample and
                 r.property == "GlaPlus.Laws.Distributed.linearizable/4",
               Check.format(r)
      end
    end
  end
end
