defmodule Mix.Tasks.Gla.Diff do
  @shortdoc "Compares sampled BEAM client outcomes with exhaustive model outcomes"
  @moduledoc """
      mix gla.diff SCENARIO.exs [--trials N] [--timeout SECONDS] [--exits | --mailboxes | --resources]

      mix gla.diff --options TARGET [--case N] [--timeout SECONDS]
      mix gla.diff --arguments TARGET [--case N] [--timeout SECONDS]

  With `--options` or `--arguments`, compare generated option lists or
  argument values on a built-in API. Each mode accepts `list` for its
  target names or `all` for every target. Each case is deterministic and runs
  once on a fresh VM. A difference in either direction gives status 1.
  Unsupported cases and incomplete searches give 2 unless another case
  differs. A model crash or deadlock on an isolated probe counts as a
  difference if the BEAM returns. A later command error still leaves
  status 1 after a difference. Use `--case N` to run one case.

  In scenario mode, compares the clients' joint return values on one,
  two or three nodes. The model enumerates all such results in bounds,
  replacing the scenario's properties and observation. Each trial starts
  fresh VMs with the same compiled files. The default is ten trials,
  each with up to five seconds after VM and link setup.

  With `nodes:`, use client processes only, optionally with `--exits`.
  Trials start peers on loopback with the scenario's initial links.
  Use `node(pid)` to address a peer. Node names in results become the
  scenario names. To observe monitor notifications, have the client
  return them in order using plain data. Node stops, restarts and
  distributed mailbox and resource snapshots are outside this comparison.

  BEAM trials cannot enforce `timer_budgets:`. They also start servers
  one at a time. If a server after the first is in `registered:`, the
  model can see its name earlier. Either condition gives status 2.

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

  With `--resources`, compare each normal return, direct outgoing
  monitor counts by client, links to clients and the number of ETS
  tables owned by each client. The same restrictions as for mailboxes
  apply. All monitors must be of client pids.

  Use plain data. Pids, ports, references and functions cannot
  be compared across VMs. In these modes, literal data matching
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
        strict: [
          options: :string,
          arguments: :string,
          case: :integer,
          trials: :integer,
          timeout: :integer,
          exits: :boolean,
          mailboxes: :boolean,
          resources: :boolean
        ]
      )

    timeout = Keyword.get(opts, :timeout, 5)

    target = opts[:options] || opts[:arguments]
    catalog = if opts[:arguments], do: GlaPlus.Diff.Arguments, else: GlaPlus.Diff.Options

    valid =
      if target do
        paths == [] and length(Keyword.take(opts, [:arguments, :options])) == 1 and
          not Enum.any?([:exits, :mailboxes, :resources, :trials], &Keyword.has_key?(opts, &1)) and
          (is_nil(opts[:case]) or (opts[:case] > 0 and target not in ["all", "list"]))
      else
        Enum.count([:exits, :mailboxes, :resources], &opts[&1]) <= 1 and length(paths) == 1 and
          Keyword.get(opts, :trials, 10) > 0 and is_nil(opts[:case])
      end

    unless valid and invalid == [] and timeout in 1..4_294_967 do
      raise ArgumentError,
            "usage: mix gla.diff SCENARIO.exs [--trials N] [--timeout SECONDS] [--exits | --mailboxes | --resources] or mix gla.diff (--options | --arguments) TARGET [--case N] [--timeout SECONDS]"
    end

    Mix.Task.run("compile")

    case target do
      nil ->
        scenario(hd(paths), opts, timeout)

      "list" ->
        Mix.shell().info(Enum.join(catalog.targets(), "\n"))
        0

      target ->
        probes(catalog, target, opts[:case], timeout)
    end
  rescue
    e -> cannot_run(Exception.message(e))
  catch
    kind, reason -> cannot_run(Exception.format(kind, reason, __STACKTRACE__))
  end

  defp scenario(path, opts, timeout) do
    trials = Keyword.get(opts, :trials, 10)

    {mode, what, label} =
      cond do
        opts[:exits] -> {:exits, "returns and exits", "outcomes"}
        opts[:resources] -> {:resources, "returns and resources", "outcomes"}
        opts[:mailboxes] -> {:mailboxes, "returns and mailboxes", "outcomes"}
        true -> {:returns, "returns only", "returns"}
      end

    Mix.shell().info(
      "Comparing client #{what}. Scenario properties and observations are replaced."
    )

    case GlaPlus.Diff.run(path, trials, timeout * 1000, mode) do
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
  end

  defp probes(catalog, target, index, timeout) do
    counts =
      GlaPlus.Diff.Probes.run(catalog, target, index, timeout * 1000, fn t, id, args, result ->
        label = "#{t} --case #{id} #{show(args)}"

        case result do
          :same ->
            if index, do: Mix.shell().info("MATCHED #{label}")

          {:different, beam, model} ->
            Mix.shell().error("DIFFERENT #{label}\nBEAM #{show(beam)}\nModel #{show(model)}")

          {:incomplete, reason} ->
            Mix.shell().error("INCOMPLETE #{label}\n#{reason}")
        end
      end)

    Mix.shell().info(
      "#{counts.same} matched, #{counts.different} different, #{counts.incomplete} incomplete"
    )

    cond do
      counts.different > 0 -> 1
      counts.incomplete > 0 -> 2
      true -> 0
    end
  catch
    {:interrupted_sweep, message} ->
      Mix.shell().error("Sweep stopped after a difference: " <> message)
      1

    {:unexpected_cases, t, ids, extra} ->
      Mix.shell().error(
        "DIFFERENT #{t} for cases #{show(ids)}. Unexpected model case ids #{show(extra)}"
      )

      1
  end

  defp show(value), do: inspect(value, structs: false, charlists: :as_lists)

  defp cannot_run(message) do
    Mix.shell().error("mix gla.diff: " <> message)
    3
  end
end
