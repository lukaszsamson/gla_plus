defmodule GlaPlus.Replay.Launcher do
  @moduledoc false

  # On Unix OTP puts the port child in its own process group. The watcher
  # is still in that group when it signals it, even if Elixir has just
  # exited. It never has to look up or signal a saved process ID.
  # The replay itself gets no launcher input. The watcher waits on a copy
  # of the port input and also cleans up if the launcher loses the port.
  @watchdog ~S"""
  exec 3<&0
  (
    if IFS= read -r _ || kill -0 "$$"; then
      trap '' TERM
      kill -s TERM -- "-$$"
      sleep 1
      kill -s KILL -- "-$$"
    fi
  ) <&3 3<&- >/dev/null 2>&1 &
  exec "$@" </dev/null 3<&-
  """
  @cleanup_timeout 3_000
  @max_receive_timeout 4_294_967_295
  @success_line ~r/(?:\A|\n)(?:REPRODUCED|OUTCOME MATCHED)\r?\n\z/

  @doc "Runs a replay script in the current directory and returns its combined output and status."
  def run(path, timeout_ms) do
    elixir = System.find_executable("elixir") || raise "elixir is missing from PATH"
    deadline = now() + timeout_ms

    port =
      Port.open({:spawn_executable, "/bin/sh"}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: ["-c", @watchdog, "gla.replay", elixir, Path.expand(path)]
      ])

    try do
      case collect(port, deadline, []) do
        {:exit, status, chunks} ->
          output = output(chunks)
          {output, checked_status(status, output)}

        {:deadline, chunks} ->
          stop(port)

          chunks =
            case collect(port, now() + @cleanup_timeout, chunks) do
              {:exit, _status, chunks} -> chunks
              {:deadline, chunks} -> chunks
            end

          {output(chunks), :timeout}
      end
    after
      close(port)
    end
  end

  defp checked_status(0, output),
    do: if(Regex.match?(@success_line, output), do: 0, else: :no_verdict)

  defp checked_status(status, _output), do: status

  defp collect(port, deadline, chunks) do
    left = deadline - now()

    if left <= 0 do
      {:deadline, chunks}
    else
      receive do
        {^port, {:data, data}} -> collect(port, deadline, [data | chunks])
        {^port, {:exit_status, status}} -> {:exit, status, chunks}
      after
        min(left, @max_receive_timeout) -> collect(port, deadline, chunks)
      end
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
  defp output(chunks), do: chunks |> Enum.reverse() |> IO.iodata_to_binary()

  # (The port may have closed just as the deadline expired.)
  defp stop(port) do
    Port.command(port, "\n", [:nosuspend])
  rescue
    ArgumentError -> :ok
  end

  defp close(port) do
    Port.close(port)
  rescue
    ArgumentError -> :ok
  end
end
