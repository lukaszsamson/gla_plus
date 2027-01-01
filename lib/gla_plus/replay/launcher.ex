defmodule GlaPlus.Replay.Launcher do
  @moduledoc false

  # OTP puts the port child in its own process group. Further ports
  # opened by the child can have groups of their own. At the deadline
  # remember only descendants of this replay outside its group. Check
  # their start times again before stopping survivors of the grace period.
  @watcher ~S"""
  if IFS= read -r _ || kill -0 "$1"; then
    trap "" TERM
    children=$(ps -ax -o pid=,ppid=,pgid=,lstart= | awk -v root="$1" -v watcher="$$" '
      { parent[$1]=$2; group[$1]=$3; birth[$1]=$4 $5 $6 $7 $8 }
      END {
        if (group[root] != root || group[watcher] != root) exit
        print root, birth[root]
        for (p in parent) {
          q=p
          while (q > 1 && q != watcher && q != root) q=parent[q]
          if (q == root && group[p] != root) print p, birth[p]
        }
      }')
    [ -n "$children" ] && kill -s TERM "$1"
    sleep 1
    echo "$children" | while read -r pid birth; do
      [ -n "$pid" ] && [ "$(ps -p "$pid" -o lstart= | tr -d " ")" = "$birth" ] && kill -s KILL "$pid"
    done
    kill -s KILL -- "-$1"
  fi
  """
  @watchdog ~S"""
  exec 3<&0
  /bin/sh -c "$1" watcher "$$" <&3 3<&- >/dev/null 2>&1 &
  shift
  exec "$@" </dev/null 3<&-
  """
  @cleanup_timeout 3_000
  @max_receive_timeout 4_294_967_295
  @success_line ~r/(?:\A|\n)(?:REPRODUCED|OUTCOME MATCHED)(?: WITH DELAYED MESSAGES)?\r?\n\z/

  # Allow startup and cleanup outside the distributed script's own limit.
  def timeout(path) do
    with {:ok, header} <- File.open(path, [:read, :binary], &IO.binread(&1, 512)),
         true <- is_binary(header),
         [_, ms] <- Regex.run(~r/^# GLA replay limit (\d{1,10}) ms$/m, header) do
      String.to_integer(ms) + 10_000
    else
      _ -> 60_000
    end
  end

  @doc "Returns stdout and status. Standard error goes directly to the terminal."
  def run(path, timeout_ms) do
    elixir = System.find_executable("elixir") || raise "elixir is missing from PATH"
    deadline = now() + timeout_ms

    port =
      Port.open({:spawn_executable, "/bin/sh"}, [
        :binary,
        :exit_status,
        args: ["-c", @watchdog, "gla.replay", @watcher, elixir, Path.expand(path)]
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

  defp checked_status(1, output),
    do: if(Regex.match?(~r/(?:\A|\n)NOT REPRODUCED\r?\n\z/, output), do: 1, else: :launch_failed)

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
