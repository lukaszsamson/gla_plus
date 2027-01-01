defmodule GlaPlus.ReplayLauncherTest do
  use ExUnit.Case, async: false

  alias GlaPlus.Replay.Launcher

  @moduletag :tmp_dir
  # The deadlines include starting a fresh VM, sometimes two.
  @moduletag :timing
  @moduletag timeout: 900_000
  # for a script that ends by itself
  @enough 120_000

  test "status 0 requires an exact final success verdict", %{tmp_dir: dir} do
    for verdict <- [
          "REPRODUCED",
          "OUTCOME MATCHED",
          "REPRODUCED WITH DELAYED MESSAGES",
          "OUTCOME MATCHED WITH DELAYED MESSAGES"
        ] do
      output = "TRACE MATCHED\n#{verdict}\n"
      assert {^output, 0} = Launcher.run(script(dir, "IO.write(#{inspect(output)})"), @enough)
    end

    for output <- [
          "",
          "TRACE MATCHED\n",
          "NOT REPRODUCED\n",
          "REPRODUCED by another run\n",
          "NOT REPRODUCED WITH DELAYED MESSAGES\n",
          "REPRODUCED\nadditional output\n",
          "REPRODUCED"
        ] do
      assert {^output, :no_verdict} =
               Launcher.run(script(dir, "IO.write(#{inspect(output)})"), @enough)
    end
  end

  test "script failure, refusal and signal statuses pass through", %{tmp_dir: dir} do
    for {line, status} <- [
          {"NOT REPRODUCED", 1},
          {"NO VERDICT (no expectation was given)", 2},
          {"COULD NOT REPLAY: step 1: the result differed", 3},
          {"REPRODUCED", 131},
          {"REPRODUCED", 143}
        ] do
      path = script(dir, "IO.puts(#{inspect(line)})\nSystem.halt(#{status})")
      assert {^line, ^status} = path |> Launcher.run(@enough) |> trim_line()
    end
  end

  test "a deadline wins when the script prints a verdict and then exits 0 on TERM", %{
    tmp_dir: dir
  } do
    stopped = Path.join(dir, "stopped")

    path =
      script(dir, """
      {:ok, _} = System.trap_signal(:sigterm, fn ->
        File.write!(#{inspect(stopped)}, "TERM")
        System.halt(0)
      end)

      IO.puts("OUTCOME MATCHED")
      Process.sleep(:infinity)
      """)

    assert {"OUTCOME MATCHED\n", :timeout} = stopped_after(path, ~r/^OUTCOME MATCHED$/m)
    assert File.read!(stopped) == "TERM"
  end

  test "the fallback stops an unresponsive replay and its standard IO peer", %{tmp_dir: dir} do
    path =
      script(dir, """
      :os.set_signal(:sigterm, :ignore)
      {:ok, peer, _} = :peer.start_link(%{connection: :standard_io, args: [~c"+S", ~c"2"]})
      IO.puts(System.pid())
      IO.puts(:peer.call(peer, :os, :getpid, []))
      Process.sleep(:infinity)
      """)

    assert {output, :timeout} = stopped_after(path, ~r/^\d+\n\d+$/m)
    assert [replay, peer] = String.split(output, "\n", trim: true)
    assert_dead(replay)
    assert_dead(peer)
  end

  test "the Mix command returns 2 for a clean exit without a verdict", %{tmp_dir: dir} do
    path = script(dir, "IO.puts(\"TRACE MATCHED\")")

    assert {output, 2} = System.cmd("mix", ["gla.replay", path], stderr_to_stdout: true)
    assert output =~ "TRACE MATCHED"
    assert output =~ "without a final verdict"
  end

  test "stderr cannot supply a success verdict", %{tmp_dir: dir} do
    path = script(dir, ~s|IO.puts(:stderr, "REPRODUCED")|)
    assert {output, 2} = System.cmd("mix", ["gla.replay", path], stderr_to_stdout: true)
    assert output =~ "without a final verdict"
  end

  test "a missing or invalid file is a launch failure", %{tmp_dir: dir} do
    for path <- [Path.join(dir, "missing.exs"), script(dir, "defmodule")] do
      assert {_, 4} = System.cmd("mix", ["gla.replay", path], stderr_to_stdout: true)
    end
  end

  test "status 1 after a success line is a script failure", %{tmp_dir: dir} do
    path = script(dir, "IO.puts(\"REPRODUCED\")\nSystem.halt(1)")
    assert {output, 4} = System.cmd("mix", ["gla.replay", path], stderr_to_stdout: true)
    assert output =~ "REPRODUCED\n"
    assert output =~ "status 1 without a final NOT REPRODUCED line"
  end

  test "the distributed script supplies its limit", %{tmp_dir: dir} do
    assert Launcher.timeout(script(dir, "# GLA replay limit 142000 ms\n")) == 152_000
    assert Launcher.timeout(script(dir, "")) == 60_000
  end

  test "the deadline also ends a script's own OS port", %{tmp_dir: dir} do
    path =
      script(dir, """
      port = Port.open({:spawn_executable, "/bin/sleep"}, [args: ["600"]])
      IO.puts(Port.info(port, :os_pid) |> elem(1))
      Process.sleep(:infinity)
      """)

    assert {pid, :timeout} = stopped_after(path, ~r/^\d+$/m)
    assert_dead(pid |> String.split("\n") |> hd())
  end

  # Runs a script that waits for ever after it has printed `line`. On a busy
  # machine it may not have got there at the deadline: then it is run again
  # with a later one.
  defp stopped_after(path, line) do
    Enum.reduce_while([3_000, 15_000, 60_000], nil, fn limit, _ ->
      {output, _} = result = Launcher.run(path, limit)
      {if(output =~ line, do: :halt, else: :cont), result}
    end)
  end

  defp script(dir, source) do
    path = Path.join(dir, "a replay.exs")
    File.write!(path, source)
    path
  end

  defp trim_line({output, status}), do: {String.trim_trailing(output, "\n"), status}

  defp assert_dead(pid) do
    assert {_, ""} = Integer.parse(pid)

    assert Enum.any?(1..500, fn _ ->
             case System.cmd("kill", ["-0", pid], stderr_to_stdout: true) do
               {_, 0} ->
                 Process.sleep(20)
                 false

               {_, _} ->
                 true
             end
           end),
           "process #{pid} survived the replay deadline"
  end
end
