defmodule GlaPlus.Fuzz.Differential do
  @moduledoc """
  Generate a batch of deterministic expressions or a protocol with racing
  processes. Only an exhaustive run with at least one end gives an oracle.
  Delays are scheduling perturbations in the BEAM runs. In the model the
  same code runs with both delays zero and all interleavings enabled.
  """
  alias GlaPlus.{Check, Fuzz, Loader}

  # Use a private random stream: neither the compiler nor a TLC invocation
  # should affect the next program, or the delays of a later trial.
  def programs(seed, count) do
    {programs, _} =
      Enum.map_reduce(1..count, :rand.seed_s(:exsss, {seed, 2, 3}), fn i, state ->
        {numbers, state} = draw(state, 16, 8)
        kind = Integer.mod(seed + i - 1, 5) + 1
        {delays, state} = :rand.uniform_s(1_000_000, state)
        {%{seed: seed, index: i, numbers: numbers, kind: kind, delays: delays}, state}
      end)

    programs
  end

  defp draw(state, n, limit) do
    Enum.map_reduce(1..n, state, fn _, state ->
      {n, state} = :rand.uniform_s(limit, state)
      {n - 1, state}
    end)
  end

  # Compose the inner expressions with an outer operation, so the reduction
  # can try removing the outer operation independently of the operands.
  def sequential(%{numbers: [x, y | _] = ns, delays: seed, index: i}) do
    basic =
      ns
      |> Enum.chunk_every(2)
      |> Enum.with_index()
      |> Enum.map(fn {[x, y], i} -> {i, x, y, rem(x + y + i, 3)} end)

    # Cycle the right operand through the term classes independently of
    # the seed. Seven batches cover both orders of each pair.
    comparisons = for j <- 0..6, do: {{:compare, j, rem(j + i, 7)}, x, y, 0}
    {tree, _} = tree(:rand.seed_s(:exsss, {seed, 5, 6}), 4)
    basic ++ comparisons ++ [{{:tree, tree}, x, y, 0}]
  end

  defp tree(state, 0) do
    {i, state} = :rand.uniform_s(7, state)
    {i - 1, state}
  end

  defp tree(state, depth) do
    {choice, state} = :rand.uniform_s(7, state)
    op = elem({:closure, :guard, :catch, :dict, :map, :pair, :less}, choice - 1)
    {left, state} = tree(state, depth - 1)

    if op in [:pair, :less] do
      {right, state} = tree(state, depth - 1)
      {{op, left, right}, state}
    else
      {{op, left}, state}
    end
  end

  defp term(i) when is_integer(i),
    do: elem({"x", ":blue", "{x, y}", "%{x => y}", "[]", "[y, x]", "<<y, x>>"}, i)

  defp term({:pair, l, r}), do: "{#{term(l)}, #{term(r)}}"
  defp term({:less, l, r}), do: "(input(#{term(l)}) < input(#{term(r)}))"
  defp term({:map, t}), do: "Map.fetch!(%{x => #{term(t)}}, x)"
  defp term({:closure, t}), do: "(fn item -> {item, x} end).(#{term(t)})"

  defp term({:guard, t}),
    do: "(case #{term(t)} do z when is_integer(z) -> z + y; z -> {z, :other} end)"

  defp term({:catch, t}), do: "(try do throw({y, #{term(t)}}) catch {^y, caught} -> caught end)"
  defp term({:dict, t}), do: "(Process.put(:item, #{term(t)}); Process.delete(:item))"

  defp subtrees(t) when is_integer(t), do: []
  defp subtrees({op, t}), do: [t | for(v <- subtrees(t), do: {op, v})]

  defp subtrees({op, l, r}),
    do: [l, r] ++ for(v <- subtrees(l), do: {op, v, r}) ++ for(v <- subtrees(r), do: {op, l, v})

  defp expression({which, a, b, outer}) do
    body =
      case which do
        {:tree, tree} ->
          term(tree)

        {:compare, l, r} ->
          "left = input(#{term(l)}); right = input(#{term(r)}); {left < right, left == right, left > right}"

        0 ->
          "case {x, y} do {^x, z} when z <= x and is_integer(z) -> {:le, z}; _ -> :gt end"

        1 ->
          "f = fn k -> fn v -> {k + v, x} end end; f.(y).(x)"

        2 ->
          "<<h, rest::binary>> = <<x, y, x>>; {h, rest, byte_size(rest)}"

        3 ->
          """
          send(self(), {:a, x})
          send(self(), {:b, y})
          first = receive do {_, z} when z >= y -> z end
          receive do {k, v} -> {first, k, v} end
          """

        4 ->
          """
          caught = try do
            try do
              if x < y, do: throw(x), else: exit(y)
            after
              send(self(), {:cleanup, x + y})
            end
          catch
            kind, value -> {kind, value}
          end
          receive do {:cleanup, n} -> {caught, n} end
          """

        5 ->
          """
          m = Map.put(%{x => y}, y, x)
          case m do %{^x => n} when n == y -> {map_size(m), n}; _ -> :other end
          """

        6 ->
          """
          {mod, fun} = elem(targets(), if(x < y, do: 0, else: 1))
          apply(mod, fun, [x])
          """

        7 ->
          """
          Process.put(:before, x)
          try do
            if x < y, do: raise(ArgumentError)
            Process.get(:before)
          rescue
            ArgumentError -> :rescued
          after
            Process.put(:before, y)
          end
          |> then(fn result -> {result, Process.delete(:before)} end)
          """
      end

    result =
      case outer do
        0 -> "v"
        1 -> "(fn {k, value} when k == x -> {value, k} end).({x, v})"
        2 -> "try do throw({y, v}) catch {^y, value} -> {value, x} end"
      end

    "x = input(#{a}); y = input(#{b}); _ = {x, y}; v = (#{body}); #{result}"
  end

  defp source(name, {:seq, expressions}) do
    Fuzz.module(name, Enum.map(expressions, &expression/1), """
    def input(x), do: x
    def twice(x), do: x + x
    def targets, do: {{__MODULE__, :twice}, {__MODULE__, :input}}
    def observe(view), do: view.result.client
    """)
    |> String.replace("  require Integer\n", "")
  end

  defp source(name, {:race, {kind, x, y, flag}}) do
    body =
      case kind do
        1 ->
          """
          use GenServer
          def init(n), do: {:ok, n}
          def handle_cast({:add, d}, n), do: {:noreply, n + d}
          def handle_call(:read, _, n), do: {:reply, n, n}
          def run(a, b) do
            {:ok, srv} = GenServer.start_link(__MODULE__, #{x})
            parent = self()
            spawn(fn ->
              delay(a)
              GenServer.cast(srv, {:add, #{y + 1}})
              send(parent, {:seen, GenServer.call(srv, :read, :infinity)})
            end)
            delay(b)
            read = try do
              GenServer.call(srv, :read, #{if flag, do: 1, else: ":infinity"})
            catch
              :exit, {:timeout, _} -> :timeout
            end
            seen = receive do {:seen, n} -> n end
            GenServer.stop(srv, :normal, :infinity)
            {read, seen}
          end
          """

        2 ->
          """
          def run(a, b) do
            child = spawn(fn -> delay(a); exit({:shutdown, #{x}}) end)
            delay(b)
            ref = Process.monitor(child)
            #{if flag, do: "Process.demonitor(ref, [:flush]); ref = Process.monitor(child)", else: ":ok"}
            receive do {:DOWN, ^ref, :process, ^child, reason} -> reason end
          end
          """

        3 ->
          """
          def run(a, b) do
            Process.flag(:trap_exit, true)
            child = spawn(fn -> delay(a); exit({:shutdown, #{x}}) end)
            delay(b)
            Process.link(child)
            #{if flag, do: "Process.link(child)", else: ":ok"}
            receive do {:EXIT, ^child, reason} -> reason end
          end
          """

        4 ->
          """
          def run(a, b) do
            me = self()
            timer = :erlang.start_timer(#{rem(y, 3)}, me, #{x})
            spawn(fn -> delay(a); send(me, :mail) end)
            delay(b)
            receive do
              {:timeout, ^timer, n} -> receive do :mail -> {:timer, n} end
              :mail -> receive do {:timeout, ^timer, n} -> {:mail, n} end
            end
          end
          """

        {:ets, worker, caller} ->
          """
          def run(a, b) do
            table = :ets.new(:values, [:public, :set])
            true = :ets.insert(table, {:key, #{x}})
            task = Task.async(fn ->
              delay(a)
              #{ets(worker, x + y + 1)}
              :ets.lookup(table, :key)
            end)
            delay(b)
            #{ets(caller, x + 1)}
            first = :ets.lookup(table, :key)
            {first, Task.await(task, :infinity)}
          end
          """
      end

    """
    defmodule #{inspect(name)} do
      def observe(view), do: view.result.client
      def delay(0), do: :ok
      def delay(ms), do: Process.sleep(ms)
      #{body}
    end
    """
  end

  defp ets(actions, n) do
    Enum.map_join(actions, "\n", fn
      :delete -> ":ets.delete(table, :key)"
      op -> ":ets.#{op}(table, {:key, #{n}})"
    end)
  end

  def race(%{numbers: [x, y, a, b, c, d | _], kind: 5}) do
    ops = fn ns -> Enum.map(ns, &elem({:insert, :insert_new, :delete}, rem(&1, 3))) end
    {{:ets, ops.([a, b]), ops.([c, d])}, x, y, false}
  end

  def race(%{numbers: [x, y, z | _], kind: k}), do: {k, x, y, rem(z, 2) == 0}

  def delays(%{delays: seed}, trials) do
    {delays, _} =
      Enum.map_reduce(1..trials, :rand.seed_s(:exsss, {seed, 7, 9}), fn _, state ->
        draw(state, 2, 5)
      end)

    [[0, 4], [4, 0], [0, 0] | delays]
  end

  defp scenario(name, path, args) do
    %{
      name: "differential",
      files: [path],
      clients: [client: {name, :run, args}],
      observe: {name, :observe},
      async_signals: true,
      shared_ets: true,
      clock: true,
      bounds: %{max_int: 255, max_mailbox: 5, max_stack: 32, max_call_timeouts: 2}
    }
  end

  def check(p, program, schedules) do
    case compare(program, schedules) do
      :same ->
        :ok

      different ->
        {smaller, {:different, {delay, beam}, ends}} = shrink(program, different)
        path = regression(p, smaller, delay, beam)

        raise "delays #{inspect(delay)}: BEAM #{inspect(beam)}, model #{inspect(ends)}. Run mix test #{path}"
    end
  rescue
    error ->
      reraise "seed #{p.seed}, program #{p.index}: #{Exception.message(error)}", __STACKTRACE__
  end

  # Losing a rare schedule during reduction must never lose its witness.
  defp shrink({:race, race}, different) do
    {small, mismatch} = shrink_race(race, different, &compare({:race, &1}, [&2]))
    {{:race, small}, mismatch}
  end

  defp shrink({:seq, expressions}, different) do
    {small, mismatch} = shrink(expressions, different, &compare({:seq, &1}, [[]]))
    {{:seq, small}, mismatch}
  end

  def shrink_race(
        {kind, x, y, flag} = program,
        {:different, {delay, beam}, _} = different,
        compare
      ) do
    shorter =
      case kind do
        {:ets, left, right} ->
          for(
            {_, i} <- Enum.with_index(left),
            do: {{:ets, List.delete_at(left, i), right}, x, y, flag}
          ) ++
            for {_, i} <- Enum.with_index(right),
                do: {{:ets, left, List.delete_at(right, i)}, x, y, flag}

        _ ->
          []
      end

    candidates = shorter ++ [{kind, x, y, false}, {kind, 0, y, flag}, {kind, x, 0, flag}]

    Enum.find_value(candidates, {program, different}, fn candidate ->
      if candidate != program do
        case compare.(candidate, delay) do
          {:different, {^delay, ^beam}, _} = smaller -> shrink_race(candidate, smaller, compare)
          _ -> nil
        end
      end
    end)
  end

  def shrink(expressions, different, compare) do
    indices = Enum.with_index(expressions)
    drops = for {_, i} <- indices, length(expressions) > 1, do: List.delete_at(expressions, i)

    simpler =
      for {{k, x, y, outer}, i} <- indices,
          small <- [{k, x, y, 0}, {k, 0, y, outer}, {k, x, 0, outer}],
          small != {k, x, y, outer},
          do: List.replace_at(expressions, i, small)

    single = if length(expressions) > 1, do: Enum.map(expressions, &[&1]), else: []

    branches =
      for {{{:tree, t}, x, y, o}, i} <- indices,
          v <- subtrees(t),
          do: List.replace_at(expressions, i, {{:tree, v}, x, y, o})

    Enum.find_value(
      single ++ drops ++ branches ++ simpler,
      {expressions, different},
      fn candidate ->
        case compare.(candidate) do
          :same -> nil
          mismatch -> shrink(candidate, mismatch, compare)
        end
      end
    )
  end

  def regression(p, {kind, _} = program, delay, beam) do
    dir = System.get_env("GLA_FUZZ_FAILURES") || Path.join(GlaPlus.TLC.work_dir(), "failures")
    File.mkdir_p!(dir)
    id = "#{kind}_#{Integer.to_string(p.seed) |> String.replace("-", "neg")}_#{p.index}"
    path = Path.join(dir, "#{id}_test.exs")
    mod = Module.concat(GlaPlus.Generated, "Regression_#{id}")
    opts = scenario(mod, "", if(kind == :seq, do: [], else: [0, 0])) |> Map.delete(:files)

    test = ~s'''
    defmodule #{inspect(mod)}Test do
      use ExUnit.Case, async: false
      @tag :tmp_dir
      @tag :tlc
      test "BEAM observation, seed #{p.seed}, program #{p.index}, delays #{inspect(delay)}", %{tmp_dir: dir} do
        file = Path.join(dir, "regression.ex")
        File.write!(file, ~S"""
        #{source(mod, program) |> Code.format_string!() |> IO.iodata_to_binary() |> String.replace("\n", "\n        ")}
        """)
        result = GlaPlus.Check.run(Map.put(#{inspect(opts)}, :files, [file]))
        assert result.kind == :pass and result.exhaustive, GlaPlus.Check.format(result)
        expected = #{inspect(beam, limit: :infinity, printable_limit: :infinity)}
        #{if kind == :seq, do: "assert {:ok, apply(#{inspect(mod)}, :run, [])} == expected\n        assert result.terminals == [expected]", else: "assert expected in result.terminals"}
      end
    end
    '''

    File.write!(path, [Code.format_string!(test), "\n"])
    path
  end

  def compare(program, schedules, fault \\ false) do
    name =
      Module.concat(GlaPlus.Generated, "D#{System.pid()}_#{System.unique_integer([:positive])}")

    path = Path.join([GlaPlus.TLC.work_dir(), "differential", "#{name}.ex"])
    File.mkdir_p!(Path.dirname(path))
    source = source(name, program)
    File.write!(path, if(fault, do: plant(source, program), else: source))
    args = if elem(program, 0) == :seq, do: [], else: [0, 0]
    scenario = scenario(name, path, args)
    {r, _} = Code.with_diagnostics(fn -> Check.run(scenario) end)

    unless r.kind == :pass and r.exhaustive and match?([_ | _], r.terminals),
      do: raise("incomplete oracle:\n#{Check.format(r)}\n#{source}")

    if fault do
      File.write!(path, source)
      Code.with_diagnostics(fn -> Loader.compile_file(path) end)
    end

    observed = Enum.map(schedules, fn delay -> {delay, beam(name, delay)} end)

    case Enum.find(observed, fn {_, result} -> result not in r.terminals end) do
      nil when elem(program, 0) == :seq and length(r.terminals) != 1 ->
        {:different, hd(observed), r.terminals}

      nil ->
        :same

      missing ->
        {:different, missing, r.terminals}
    end
  end

  defp beam(name, args) do
    {pid, ref} = spawn_monitor(fn -> exit({:observed, apply(name, :run, args)}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:observed, result}} ->
        {:ok, result}

      {:DOWN, ^ref, :process, ^pid, reason} ->
        raise "BEAM generated client failed: #{inspect(reason)}"
    after
      5000 ->
        Process.exit(pid, :kill)
        raise "generated program blocked on BEAM: #{inspect(name)}"
    end
  end

  defp plant(text, {:seq, _}), do: String.replace(text, "z <= x", "z > x")
  # Lose the cast's update in the model. The cast and the worker's read
  # come from the same process, so every real run detects this fault.
  defp plant(text, {:race, {1, _, _, _}}),
    do: String.replace(text, "n + d}", "n + d * 0}")
end
