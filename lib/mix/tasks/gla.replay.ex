defmodule Mix.Tasks.Gla.Replay do
  @shortdoc "Runs a replay script and checks its verdict"
  @moduledoc """
      mix gla.replay REPLAY.exs [--timeout SECONDS]

  Runs a script written by `mix gla.check --replay` in the current directory
  and prints the script's output. On Unix, `--timeout` sets the execution
  deadline in whole seconds (default: 60), including the child's startup.

  The script's exit status is passed through. Status 0 requires a final
  `REPRODUCED` or `OUTCOME MATCHED` line. The launcher exits with 2 if the
  script returns 0 without that line, or with 124 if the deadline expires.
  """
  use Mix.Task

  @impl true
  def run(args) do
    {opts, paths, invalid} = OptionParser.parse(args, strict: [timeout: :integer])
    timeout = Keyword.get(opts, :timeout, 60)

    if invalid != [] or length(paths) != 1 or timeout <= 0 do
      Mix.raise("usage: mix gla.replay REPLAY.exs [--timeout SECONDS]")
    end

    [path] = paths
    {output, status} = GlaPlus.Replay.Launcher.run(path, timeout * 1_000)
    IO.binwrite(output)

    case status do
      0 ->
        :ok

      :no_verdict ->
        Mix.shell().error("Replay exited successfully without a final verdict.")
        exit({:shutdown, 2})

      :timeout ->
        Mix.shell().error("Replay exceeded its #{timeout} s deadline.")
        exit({:shutdown, 124})

      status ->
        exit({:shutdown, status})
    end
  end
end
