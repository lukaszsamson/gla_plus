defmodule GlaPlus.Step215LookupStepTest do
  @moduledoc """
  A lookup of a name is a step of its own however the code that makes it is
  reached: `&Process.whereis/1` and `&Mod.fun/1` handed to `Task`, `Agent`,
  `Stream` or `Enum`, closures in terms, in the process dictionary, in
  tables, returned from functions, called by recursive functions. The law
  (no process is found under both of two names that one process has in
  turn) can fail on the BEAM in each form, and the check finds it. So with
  the links of a process and with an update of a shared table.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, LookupForms, ModelBatch, RealRuns, TLC}
  @compile {:no_warn_undefined, [Fix.Step215.Links]}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000

  setup_all do
    Code.put_compiler_option(:ignore_module_conflict, true)
    dir = Path.join([TLC.work_dir(), "step215", System.pid()])
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp spec(dir, name, source, extra \\ %{}) do
    path = Path.join(dir, "#{name}.ex")
    File.write!(path, source)

    Map.merge(
      %{
        name: "step215_#{name}",
        files: [path],
        keep_alive: [:c1],
        bounds: %{max_mailbox: 6, max_int: 5000, max_spawns: 6, max_stack: 60}
      },
      extra
    )
  end

  # read/1 on the BEAM, while a process has the two names in turn: does it
  # find a process under both, within the time?
  defp both_on_the_beam?(mod) do
    RealRuns.alone(fn ->
      holder = spawn(fn -> Process.sleep(:infinity) end)
      mover = spawn(fn -> move(holder) end)

      {reader, ref} =
        spawn_monitor(fn -> exit({:both, both?(mod, System.monotonic_time(:millisecond))}) end)

      assert_receive {:DOWN, ^ref, _, ^reader, {:both, answer}}, 60_000

      for pid <- [mover, holder] do
        ref = Process.monitor(pid)
        Process.exit(pid, :kill)
        assert_receive {:DOWN, ^ref, _, _, _}, 5_000
      end

      answer
    end)
  end

  defp move(holder) do
    Process.register(holder, :s215_a)
    Process.unregister(:s215_a)
    Process.register(holder, :s215_b)
    Process.unregister(:s215_b)
    move(holder)
  end

  defp both?(mod, start) do
    case mod.read([:s215_a, :s215_b]) do
      [x, y] when is_pid(x) and is_pid(y) -> true
      _ -> System.monotonic_time(:millisecond) - start < 40_000 and both?(mod, start)
    end
  end

  for {name, form} <- LookupForms.wrong() ++ LookupForms.right() do
    if name not in [:task_remote, :filter, :tuple_arg], do: @tag(:full)

    test "two lookups: #{name}", %{dir: dir} do
      name = unquote(name)
      source = LookupForms.source(name, unquote(Macro.escape(form)))
      mod = LookupForms.module(name)
      Code.compile_string(source)
      assert both_on_the_beam?(mod)

      {r, _} = ModelBatch.single(spec(dir, name, source), mod, :run, [])
      assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
      assert Check.format(r) =~ "found_under_both"
    end
  end

  # ---- the links of the caller

  @links ~S"""
  defmodule Fix.Step215.Links do
    def linked?(p) do
      {:links, l} = Process.info(self(), :links)
      p in l
    end

    def seen(_, 0, acc), do: acc
    def seen(p, n, acc), do: seen(p, n - 1, [linked?(p) | acc])

    def twice(:row, p), do: [linked?(p), linked?(p)]
    def twice(:map, p), do: Enum.map([p, p], &__MODULE__.linked?/1)
    def twice(:rec, p), do: Enum.reverse(seen(p, 2, []))
    def twice(:fun, p), do: (f = fn -> linked?(p) end; [f.(), f.()])

    def run(how) do
      Process.flag(:trap_exit, true)
      p = spawn_link(fn -> receive do :go -> :ok end end)
      send(p, :go)
      twice(how, p)
    end

    # (what is linked ends at some moment while the pairs are read)
    def until_gone(how, p) do
      case twice(how, p) do
        [true, true] -> until_gone(how, p)
        pair -> pair
      end
    end

    def spin(0), do: :ok
    def spin(n), do: spin(n - 1)
  end
  """

  for how <- [:row, :map, :rec, :fun] do
    if how != :map, do: @tag(:full)

    test "two reads of the links: #{how}", %{dir: dir} do
      how = unquote(how)
      mod = Fix.Step215.Links
      Code.compile_string(@links)

      seen =
        RealRuns.alone(fn ->
          Task.await(
            Task.async(fn ->
              Process.flag(:trap_exit, true)

              Enum.any?(1..20_000, fn i ->
                p = spawn_link(fn -> mod.spin(20_000 + rem(i * 7919, 5000)) end)
                pair = mod.until_gone(how, p)
                assert_receive {:EXIT, ^p, _}, 5_000
                pair == [true, false]
              end)
            end),
            120_000
          )
        end)

      assert seen

      r =
        Check.run(
          Map.merge(spec(dir, "links_#{how}", @links), %{
            clients: [c1: {mod, :run, [how]}],
            props: "scenarios/results_props.tla",
            observe: true
          })
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)

      pairs = for obs <- r.terminals, do: TLC.Value.to_elixir(value(obs))
      assert Enum.sort(Enum.uniq(pairs)) == [[false, false], [true, false], [true, true]]
    end
  end

  defp value(obs) do
    ["ok", v] = TLC.Value.get(obs, {:mv, "c1"})
    v
  end

  # ---- an update of a shared table

  @bumps [
    direct: "bump(t)",
    each: "Enum.each([t], &__MODULE__.bump/1)",
    stream: "[t] |> Stream.map(&__MODULE__.bump/1) |> Enum.to_list()",
    in_a_map: "call(%{f: &__MODULE__.bump/1}, t)",
    mod_in_variable: "m = Keyword.get([m: __MODULE__], :m)\nEnum.each([t], &m.bump/1)",
    pdict: "Process.put(:f, &__MODULE__.bump/1)\ncalled(t, 1)"
  ]

  for {name, call} <- @bumps do
    if name != :in_a_map, do: @tag(:full)

    test "a lost update of a shared table: #{name}", %{dir: dir} do
      mod = Module.concat(Fix.Step215, "Bump#{unquote(name)}")

      source = """
      defmodule #{inspect(mod)} do
        def bump(t) do
          [{:k, n}] = :ets.lookup(t, :k)
          :ets.insert(t, {:k, n + 1})
          :ok
        end

        def call(%{f: f}, x), do: f.(x)
        def called(_, 0), do: :ok
        def called(t, n) do
          Process.get(:f).(t)
          called(t, n - 1)
        end

        def add(_, 0), do: :ok
        def add(t, n) do
          #{unquote(call)}
          add(t, n - 1)
        end

        def run(times) do
          t = :ets.new(:t, [:public])
          :ets.insert(t, {:k, 0})
          me = self()
          for _ <- 1..2, do: spawn(fn -> add(t, times); send(me, :done) end)
          for _ <- 1..2, do: receive(do: (:done -> :ok))
          n = :ets.lookup_element(t, :k, 2)
          if n < 2 * times, do: exit(:lost)
          n
        end
      end
      """

      Code.compile_string(source)

      lost =
        RealRuns.alone(fn ->
          Enum.any?(1..100, fn _ ->
            {pid, ref} = spawn_monitor(fn -> mod.run(5_000) end)
            assert_receive {:DOWN, ^ref, _, ^pid, reason}, 20_000
            reason == :lost
          end)
        end)

      assert lost

      r =
        Check.run(
          Map.merge(spec(dir, "bump_#{unquote(name)}", source, %{shared_ets: true}), %{
            clients: [c1: {mod, :run, [1]}]
          })
        )

      assert r.kind == :counterexample and Check.format(r) =~ "lost", Check.format(r)
    end
  end
end
