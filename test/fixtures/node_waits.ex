defmodule Fix.NodeWaits do
  @moduledoc false
  # For real nodes only: processes that wait where the line says, or end
  # without a result (test/step199_where_test.exs).

  def done(_other), do: :done

  # This is a private peer. No other test shares its backtrace depth.
  def no_frames(other) do
    :erlang.system_flag(:backtrace_depth, 0)
    in_receive(other)
  end

  def in_receive(_other) do
    receive do: (:never -> :ok)
    :unreachable
  end

  # the name server answers nobody
  def in_sync(_other) do
    :ok = :sys.suspend(:global_name_server)
    # the call that waits:
    :ok = :global.sync()
    :unreachable
  end

  # (Process.exit/2 is asynchronous from Elixir 1.21 on)
  def killed(_other) do
    Process.exit(self(), :kill)
    receive do: (:never -> :ok)
  end

  def restarts(other) do
    :ok = GlaPlus.Node.stop(node(other))
    :ok = GlaPlus.Node.start(node(other))
    :done
  end

  def in_receive(_b, _c), do: in_receive(nil)
  def in_sync(_a, _c), do: in_sync(nil)
  def done(_a, _b), do: :done
end
