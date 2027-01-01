defmodule Mix.Tasks.Gla.Replay do
  @shortdoc "Runs a replay script and checks its verdict"
  @moduledoc """
      mix gla.replay REPLAY.exs [--timeout SECONDS]

  Runs a script written by `mix gla.check --replay` in the current directory
  and prints the script's output. On Unix, `--timeout` sets the execution
  deadline in whole seconds, including startup. By default it allows the
  distributed script's own limit plus 10 seconds, or 60 seconds for scripts
  without a declared limit.

  At the deadline the launcher stops the replay group and checks for
  surviving descendants. A background process in another group whose
  parent has already exited can escape this check. Scripts must clean
  up their own children on normal exit.

  Status 1 requires a final `NOT REPRODUCED` line. A launch or script
  error with status 1 exits with 4. Status 0 requires a final
  `REPRODUCED` or `OUTCOME MATCHED` line, with or without ` WITH DELAYED
  MESSAGES` (see `GlaPlus.Replay`). The launcher exits with 2 if the
  script returns 0 without that line, or with 124 if the deadline expires.
  """
  use Mix.Task

  @impl true
  def run(args) do
    {opts, paths, invalid} = OptionParser.parse(args, strict: [timeout: :integer])
    timeout = opts[:timeout]

    if invalid != [] or length(paths) != 1 or (timeout != nil and timeout <= 0) do
      Mix.raise("usage: mix gla.replay REPLAY.exs [--timeout SECONDS]")
    end

    [path] = paths
    limit = if timeout, do: timeout * 1_000, else: GlaPlus.Replay.Launcher.timeout(path)
    {output, status} = GlaPlus.Replay.Launcher.run(path, limit)
    IO.binwrite(output)

    case status do
      0 ->
        :ok

      :no_verdict ->
        Mix.shell().error("Replay exited successfully without a final verdict.")
        exit({:shutdown, 2})

      :launch_failed ->
        Mix.shell().error("Replay exited with status 1 without a final NOT REPRODUCED line.")
        exit({:shutdown, 4})

      :timeout ->
        Mix.shell().error("Replay exceeded its #{div(limit, 1000)} s deadline.")
        exit({:shutdown, 124})

      status ->
        exit({:shutdown, status})
    end
  end
end
