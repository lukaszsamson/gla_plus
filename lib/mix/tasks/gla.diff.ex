defmodule Mix.Tasks.Gla.Diff do
  @shortdoc "Compares sampled BEAM client outcomes with exhaustive model outcomes"
  @moduledoc """
      mix gla.diff SCENARIO.exs [--trials N] [--timeout SECONDS] [--exits | --mailboxes]

  Compares the clients' joint return values on one node. The model
  enumerates all such results in bounds, replacing the scenario's
  properties and observation. Each real trial starts a fresh VM,
  with the same compiled files. The default is ten trials, each
  with up to five seconds once the VM is up.

  With `--exits`, the joint result records `{:ok, value}` for a return
  and `{:exit, reason}` for a client that exited, even with `:normal`.
  Declare expected exits in the scenario with `expect_exit: [alice: :bye]`.
  The model must still pass all generic safety checks. Clients cannot
  use `keep_alive` in this mode since a later signal can change a
  client's final outcome after its function returned.

  With `--mailboxes`, compare each normal return together with the
  ordered messages left in that client's mailbox after all clients
  return. Include every client in `keep_alive`. This requires a
  clients-only scenario without additional processes or message
  timers, so all senders take part in the snapshot.

  Use plain data. Pids, ports, references and functions cannot
  be compared across VMs. In either optional mode, literal data matching
  the model's encodings (`:function`, `{:pid, name}`, `{:ref, name, n}`
  or `{:ets, name, n}` with a binary name) gives status 2. So does
  an exit reason shaped like `{reason, list}`, since the model
  replaces exception stacktraces with `[]`.

  Exits with 1 on a BEAM result missing from the model, 2 when
  comparison is incomplete and 3 for a command error. Status 0
  says only that the sampled outcomes are among those of the model.
  It does not check the scenario's laws or establish that all model
  outcomes are possible on the BEAM.
  """
  use Mix.Task

  @impl true
  def run(args) do
    case compare(args) do
      0 -> :ok
      code -> exit({:shutdown, code})
    end
  end

  defp compare(args) do
    {opts, paths, invalid} =
      OptionParser.parse(args,
        strict: [trials: :integer, timeout: :integer, exits: :boolean, mailboxes: :boolean]
      )

    trials = Keyword.get(opts, :trials, 10)
    timeout = Keyword.get(opts, :timeout, 5)

    unless !(opts[:exits] && opts[:mailboxes]) and invalid == [] and length(paths) == 1 and
             trials > 0 and timeout in 1..4_294_967 do
      raise ArgumentError,
            "usage: mix gla.diff SCENARIO.exs [--trials N] [--timeout SECONDS] [--exits | --mailboxes]"
    end

    Mix.Task.run("compile")

    {mode, what, label} =
      cond do
        opts[:exits] -> {:exits, "returns and exits", "outcomes"}
        opts[:mailboxes] -> {:mailboxes, "returns and mailboxes", "outcomes"}
        true -> {:returns, "returns only", "returns"}
      end

    Mix.shell().info(
      "Comparing client #{what}. Scenario properties and observations are replaced."
    )

    case GlaPlus.Diff.run(hd(paths), trials, timeout * 1000, mode) do
      {:sampled, count, unseen} ->
        Mix.shell().info(
          "BEAM trials: #{trials}. Distinct joint #{label}: #{count}. All sampled #{label} are in the model."
        )

        Mix.shell().info("Model results not sampled: #{MapSet.size(unseen)}")

        if MapSet.size(unseen) > 0,
          do: Mix.shell().info("One unseen result: #{show(Enum.min(unseen))}")

        0

      {:missing, n, value, ends} ->
        Mix.shell().error(
          "BEAM trial #{n} had a result missing from the model: #{show(value)}\n" <>
            "One of #{MapSet.size(ends)} model results: #{show(Enum.min(ends))}"
        )

        1

      {:incomplete, reason} ->
        Mix.shell().error("INCOMPLETE: #{reason}")
        2
    end
  rescue
    e -> cannot_run(Exception.message(e))
  catch
    kind, reason -> cannot_run(Exception.format(kind, reason, __STACKTRACE__))
  end

  defp show(value), do: inspect(value, structs: false, charlists: :as_lists)

  defp cannot_run(message) do
    Mix.shell().error("mix gla.diff: " <> message)
    3
  end
end
