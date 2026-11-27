defmodule GlaPlus.Prelude do
  @moduledoc """
  Library functions as the model runs them: plain Elixir, translated like
  the scenario's own code, in place of an OTP function whose own source
  goes through machinery the model has no use for.

  Not meant to be called on the BEAM.
  """

  @doc """
  `GenServer.stop/3`. On the BEAM `proc_lib:stop/3` starts a helper
  process that monitors the server, sends it the system message
  `{terminate, Reason}` and waits for it to be gone. Here the caller does
  that itself: the kernel takes `{:"$gla_stop", reason}` in its turn, like
  any message of the mailbox, runs `terminate/2` and ends the server with
  `reason`. The timeout is not modelled.
  """
  def stop(server, reason, timeout) do
    case GenServer.whereis(server) do
      nil ->
        exit({:noproc, {GenServer, :stop, [server, reason, timeout]}})

      pid ->
        ref = Process.monitor(pid)
        send(pid, {:"$gla_stop", reason})

        receive do
          {:DOWN, ^ref, _, _, ^reason} ->
            :ok

          {:DOWN, ^ref, _, _, other} ->
            exit({other, {GenServer, :stop, [server, reason, timeout]}})
        end
    end
  end
end
