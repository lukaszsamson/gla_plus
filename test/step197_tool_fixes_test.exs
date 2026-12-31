defmodule GlaPlus.Step197ToolFixesTest do
  @moduledoc """
  Step 197: a receive clause without a translation, `:noconnect` of
  `send/3`, `inspect/1` of a struct, `$ancestors` in a task of a stream,
  improper lists as arguments, and the tools: the locale and the life of
  the JVM, messages left with the caller, exit statuses, names of
  processes, replay scripts, diagnosis, functions that call each other.
  """
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias GlaPlus.{Check, Diagnosis, Loader, RealRuns, Replay, Scenario, TLC, TwoNodes}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000
  @file_ "test/fixtures/tool_fixes.ex"
  @fix Fix.ToolFixes

  setup_all do
    dir = Path.join(System.tmp_dir!(), "gla_tool_fixes_#{System.unique_integer([:positive])}")
    :ok = TwoNodes.compile(dir, [@file_])
    on_exit(fn -> File.rm_rf!(dir) end)
    Loader.compile_file(@file_)
    {:ok, dir: dir}
  end

  defp scenario(name, fun, args, opts \\ []) do
    Map.merge(
      %{
        name: "tool_fixes_#{name}",
        files: [@file_],
        clients: [alice: {@fix, fun, args}],
        checks: [:one_outcome]
      },
      Map.new(opts)
    )
  end

  defp model(fun, args, opts \\ []) do
    r = Check.run(scenario(fun, fun, args, opts))
    assert r.kind == :pass, Check.format(r)
    r.terminals |> Enum.map(& &1.alice) |> Enum.uniq()
  end

  defp beam(fun, args) do
    {pid, ref} = spawn_monitor(fn -> exit({:value, apply(@fix, fun, args)}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:value, value}} -> [ok: value]
      {:DOWN, ^ref, :process, ^pid, reason} -> [exit: reason]
    after
      5_000 -> flunk("#{fun} did not end on the BEAM")
    end
  end

  describe "a receive clause whose pattern has no translation" do
    test "stops the check when a message gets to it" do
      for {fun, message, value} <- [
            {:bits, {:pkt, <<0xFF, 1>>}, :urgent},
            {:float, <<1.0::float-16>>, :positive}
          ] do
        assert beam(fun, [message]) == [ok: value]
        r = Check.run(scenario(fun, fun, [message]))
        assert r.kind == :unsupported, Check.format(r)
        assert r.reason =~ "a receive clause that cannot be translated"
        assert r.reason =~ "tool_fixes.ex:"
      end
    end

    test "is not asked about a message that a clause before it takes" do
      assert beam(:first, [{:other, 3}]) == [ok: 3]
      assert model(:first, [{:other, 3}]) == [ok: 3]
    end

    test "an error in a guard is still no match" do
      assert beam(:guarded, [{:n, :no_list}]) == [ok: :nothing]
      assert model(:guarded, [{:n, :no_list}]) == [ok: :nothing]
    end
  end

  describe "send/3 with :noconnect, on two nodes" do
    defp two(left, right) do
      r =
        Check.run(
          scenario(left, left, [{:pid, :bob}],
            nodes: [left: [:alice], right: [:bob]],
            clients: [
              alice: {@fix, left, [{:pid, :bob}]},
              bob: {@fix, right, [{:pid, :alice}]}
            ],
            keep_alive: [:alice, :bob],
            clock: :quiet,
            bounds: %{max_int: 2000}
          )
        )

      assert is_list(r.terminals), Check.format(r)
      {r, r.terminals |> Enum.map(&{&1.alice, &1.bob}) |> Enum.uniq() |> Enum.sort()}
    end

    for {left, right, expected} <- [
          {:cut_written, :hears, {{:noconnect, true}, :silence}},
          {:cut_erlang, :hears, {:noconnect, :silence}},
          {:cut_value, :hears, {:noconnect, :silence}},
          {:cut_name, :boxed, {:noconnect, :silence}},
          {:cut_connects, :gets, {:ok, :ping}},
          {:cut_value_connects, :gets, {:ok, :ping}},
          {:linked, :gets, {:ok, :ping}},
          {:own, :hears, {:ok, :silence}}
        ] do
      @tag :full
      test "#{left}: #{inspect(expected)}, as on real nodes", %{dir: dir} do
        {a, b} = unquote(Macro.escape(expected))
        outcome = {{:ok, a}, {:ok, b}}
        assert RealRuns.two(dir, @fix, unquote(left), unquote(right)) == outcome
        {r, outcomes} = two(unquote(left), unquote(right))
        # (gets/1 has no time limit: a model that loses the message is a
        # deadlock, and no end more)
        assert r.kind == :pass and r.exhaustive, Check.format(r)
        assert outcomes == [outcome]
      end
    end

    @tag :full
    test "the other node cuts the link meanwhile: what real nodes show is there", %{dir: dir} do
      {_, outcomes} = two(:linked, :cuts)
      assert {{:ok, :noconnect}, {:ok, true}} in outcomes
      assert {{:ok, :ok}, {:ok, true}} in outcomes
      seen = for _ <- 1..5, uniq: true, do: RealRuns.two(dir, @fix, :linked, :cuts)
      assert seen -- outcomes == []
    end
  end

  describe "values" do
    test "an improper list as an argument, with a process in it" do
      x = {[1 | 2], [:a, {:b, [1 | %{c: 2}]} | "tail"]}
      assert beam(:same, [x]) == [ok: x]
      assert model(:same, [x]) == [ok: x]

      assert [ok: [1, {:pid, _} | {:pid, _}]] =
               model(:same, [[1, {:pid, :alice} | {:pid, :alice}]])
    end

    test "inspect of a struct stops the check, at any depth" do
      point = struct!(Fix.ToolFixes.Point)
      assert [ok: "%Fix.ToolFixes.Point{x: 1, y: 2}"] = beam(:inspected, [point])

      for x <- [1..3, {:error, [%{point => 1}]}] do
        r = Check.run(scenario(:inspected, :inspected, [x]))
        assert r.kind == :unsupported, Check.format(r)
        assert r.reason =~ "inspect of a struct"
      end

      assert beam(:inspected, [%{a: {1, "b"}}]) == model(:inspected, [%{a: {1, "b"}}])
    end

    test "$ancestors in a task of a stream: the process between" do
      opts = [clock: :quiet, bounds: %{max_int: 5000, max_mailbox: 8, max_spawns: 5}]
      assert beam(:stream_parent, []) == [ok: {1, true, false}]
      assert model(:stream_parent, [], opts) == [ok: {1, true, false}]
    end

    test "24 functions that call each other are translated" do
      assert beam(:knot, [3]) ==
               model(:knot, [3], translate_timeout: 20, bounds: %{max_int: 5000})

      assert beam(:knot_sends, [12]) == [ok: :end]
      assert model(:knot_sends, [12], bounds: %{max_int: 100}) == [ok: :end]
    end
  end

  describe "the JVM" do
    test "two atoms outside ASCII are two in an ASCII locale" do
      names = ~w(LC_ALL LANG LC_CTYPE)
      before = Map.new(names, &{&1, System.get_env(&1)})
      on_exit(fn -> System.put_env(before) end)

      for locale <- ["C", "en_US.UTF-8"] do
        System.put_env(Map.new(names, &{&1, locale}))

        r =
          Check.run(scenario(:pick, :pick, [[:é, :ü]], checks: [], invariants: [{@fix, :not_u}]))

        assert r.kind == :counterexample, "#{locale}: " <> Check.format(r)
        assert List.last(r.trace).text =~ "ü"
      end
    end

    defp spinning(name),
      do: scenario(name, :spin, [1, 900_000], checks: [], bounds: %{max_int: 7_000_000})

    # the Java processes that run in directories of this name
    defp jvms(name) do
      {out, 0} = System.cmd("ps", ["-axww", "-o", "pid=,command="])

      for line <- String.split(out, "\n"),
          line =~ "java" and line =~ "tlc2.TLC" and line =~ "tool_fixes_#{name}.",
          not (line =~ "/bin/sh"),
          do: line |> String.split() |> hd()
    end

    defp wait(fun, tries \\ 200) do
      cond do
        value = fun.() -> value
        tries == 0 -> nil
        true -> Process.sleep(50) && wait(fun, tries - 1)
      end
    end

    defp started(name), do: wait(fn -> match?([_], jvms(name)) && jvms(name) end, 600)

    test "ends when the caller is killed" do
      {pid, ref} = spawn_monitor(fn -> Check.run(spinning(:killed)) end)
      assert [os_pid] = started(:killed)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, _, _, :killed}, 10_000
      gone = wait(fn -> jvms(:killed) == [] end)
      unless gone, do: System.cmd("kill", ["-9", os_pid])
      assert gone
    end

    @tag :full
    test "ends when the VM ends" do
      code = "GlaPlus.Check.run(#{inspect(spinning(:vm), limit: :infinity)})"
      paths = Enum.flat_map(:code.get_path(), &["-pa", to_string(&1)])

      port =
        Port.open({:spawn_executable, System.find_executable("elixir")}, [
          :binary,
          args: paths ++ ["-e", code]
        ])

      {:os_pid, vm} = Port.info(port, :os_pid)
      assert [os_pid] = started(:vm)
      System.cmd("kill", ["-9", to_string(vm)])
      gone = wait(fn -> jvms(:vm) == [] end)
      unless gone, do: System.cmd("kill", ["-9", os_pid])
      assert gone
    end

    @tag :full
    test "nothing is left with a caller that traps exits" do
      code = """
      Process.flag(:trap_exit, true)
      GlaPlus.Check.run(#{inspect(scenario(:trapping, :same, [1]))})
      GlaPlus.Check.run(#{inspect(scenario(:trapping, :spin, [1, 900_000], checks: [], timeout: 1, bounds: %{max_int: 7_000_000}))})
      Process.sleep(200)
      IO.inspect(Process.info(self(), :messages), label: "left")
      """

      # (a VM of its own: some of it is done once in a VM)
      paths = Enum.flat_map(:code.get_path(), &["-pa", to_string(&1)])
      {out, 0} = System.cmd("elixir", paths ++ ["-e", code], stderr_to_stdout: true)
      assert out =~ "left: {:messages, []}"
    end

    test "GLA_TLA2TOOLS can be relative to the current directory" do
      jar = TLC.jar!()
      before = System.get_env("GLA_TLA2TOOLS")

      on_exit(fn ->
        if before,
          do: System.put_env("GLA_TLA2TOOLS", before),
          else: System.delete_env("GLA_TLA2TOOLS")
      end)

      File.mkdir_p!("_gla")
      link = "_gla/tool_fixes_#{System.unique_integer([:positive])}.jar"
      File.ln_s!(jar, link)
      on_exit(fn -> File.rm(link) end)
      System.put_env("GLA_TLA2TOOLS", link)
      assert model(:same, [1]) == [ok: 1]
    end
  end

  describe "the names of processes" do
    # Every identifier with a lower-case letter in front that a generated
    # module has, and that is no process: a process with that name would
    # be defined twice.
    test "none that the generated modules use can be taken" do
      r = Check.run(Scenario.load("examples/cancel/event_after_cancel.exs"))
      ours = ~w(publisher canceller feed dispatcher reader)

      text =
        Enum.map_join(~w(GlaCode.tla MC.tla), "\n", &File.read!(Path.join(r.dir, &1)))
        |> String.replace(~r/\(\*.*?\*\)/s, " ")
        |> String.replace(~r/\\\*.*/, " ")
        |> String.replace(~r/"(?:[^"\\]|\\.)*"/, " ")
        # A TLA+ operator such as \div cannot define a name. Keep a bare
        # div, including one immediately after the conjunction /\.
        |> String.replace(~r/(?<!\/)\\(?:cap|cup|div|notin|subseteq)\b/, " ")
        |> String.replace(~r/\.[a-z]\w*/, " ")
        |> String.replace(~r/\b[a-z]\w*\s*\|->/, " ")

      names =
        Regex.scan(~r/\b[a-z][a-zA-Z0-9]+\b/, text) |> List.flatten() |> Enum.uniq()

      assert "pc" in names
      taken = names -- ours

      free =
        for name <- taken ++ ~w(content type attempt glaK),
            refused?(String.to_atom(name)) == false,
            do: name

      assert free == []
      refute refused?(:glacier)
    end

    defp refused?(name) do
      Scenario.new(scenario(:names, :same, [1], clients: [{name, {@fix, :same, [1]}}]))
      false
    rescue
      e in ArgumentError -> Exception.message(e) =~ "is a name the model's own TLA+ uses"
    end
  end

  test "a replay script with a string of 5000 characters is valid" do
    long = String.duplicate("a", 5000)

    s =
      Scenario.new(
        scenario(:long, :told, [{:pid, :alice}, {long, [long, long]}],
          checks: [],
          invariants: [{@fix, :never_told}]
        )
      )

    r = Check.run(s)
    assert r.kind == :counterexample, Check.format(r)
    script = Replay.script(r, s)
    assert {:ok, _} = Code.string_to_quoted(script)
    assert length(String.split(script, long)) == 4
  end

  @tag :full
  test "the diagnosis of examples/cancel ends with a comparison" do
    s = Scenario.load("examples/cancel/event_after_cancel.exs")
    r = Check.run(s, diagnose: true)
    assert r.kind == :counterexample
    assert {_graph, {:ok, report}} = Diagnosis.analyze(r, s)
    assert report.mailbox == "reader"
    assert report.passing == Enum.reverse(report.original)
  end

  describe "the exit status of mix gla.check" do
    defp status(args) do
      Mix.shell(Mix.Shell.IO)

      text =
        capture_io(:stderr, fn ->
          capture_io(fn ->
            send(self(), {:status, catch_exit(Mix.Tasks.Gla.Check.run(args))})
          end)
        end)

      assert_received {:status, {:shutdown, status}}
      {status, text}
    end

    test "is 3 when a check could not be run" do
      assert {3, text} = status(["nosuch.exs"])
      assert text =~ "nosuch.exs"
      assert {3, text} = status(["--no-such-option"])
      assert text =~ "usage: mix gla.check"

      path = Path.join(System.tmp_dir!(), "tool_fixes_#{System.unique_integer([:positive])}.exs")
      on_exit(fn -> File.rm(path) end)
      File.write!(path, "%{name: \"bad\", clients: [pc: {Kernel, :self, []}]}")
      assert {3, text} = status([path])
      assert text =~ "process name :pc is a name the model's own TLA+ uses"
      File.write!(path, "%{name: ")
      assert {3, _} = status([path])
    end

    @tag :full
    test "stays 1 when a scenario before the error had a counterexample" do
      assert {1, text} = status(["examples/counter/lost_update.exs", "nosuch.exs"])
      assert text =~ "nosuch.exs"
      assert {3, _} = status(["examples/counter/repaired.exs", "nosuch.exs"])
    end
  end
end
