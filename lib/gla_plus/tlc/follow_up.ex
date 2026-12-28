defmodule GlaPlus.TLC.FollowUp do
  @moduledoc false

  alias GlaPlus.TLC
  alias GlaPlus.TLC.Output

  # Only Check can open a session, for one generated model. No user TLA+
  # (which could carry state between searches), simulation or liveness.
  def enabled?(scenario) do
    System.get_env("GLA_SHARE_TLC") == "1" and scenario.workers == 1 and
      scenario.search == :exhaustive and is_nil(scenario.props) and
      scenario.properties == [] and scenario.refines == [] and
      not Enum.any?(scenario.invariants, &is_binary/1) and
      System.get_env("GLA_FAST_FP") != "1" and is_nil(System.get_env("GLA_PRIV")) and
      match?({:unix, _}, :os.type()) and TLC.jar_sha256() == TLC.pinned_sha256() and
      File.regular?(Path.join(Path.dirname(TLC.java!()), "javac"))
  end

  # The first observation is not known at parse time. MC.java supplies
  # GlaSameOutcome only for the witness run. The ordinary witness.cfg and
  # literal comparison are still written for a standalone run of TLC.
  def operators do
    ~S"""
    GlaSameOutcome(x) == Assert(FALSE, "shared witness unavailable")
    GlaSharedWitness == (halt = <<>> /\ Ended) => GlaSameOutcome(GlaObs)
    """
  end

  # RunDir.cfg generates both files. Everything up to CHECK_DEADLOCK
  # (constants, initial states, transitions, constraints and view) must be
  # identical. Nothing after the list of invariants is interchangeable.
  def request(dir, config) do
    with {model, "TRUE", original} <- read(dir, "MC.cfg"),
         {^model, deadlock, ["GlaNoHalt" | _] = names} <- read(dir, config),
         true <- length(names) <= length(original),
         true <- compatible?(names -- original, config) do
      Enum.join([deadlock | names], "\n")
    else
      _ -> nil
    end
  end

  defp compatible?([], "outcomes.cfg"), do: true
  defp compatible?(["GlaCheck_one_outcome"], "witness.cfg"), do: true
  defp compatible?(_, _), do: false

  defp read(dir, config) do
    text = File.read!(Path.join(dir, config))

    case Regex.run(~r/\A(.*)CHECK_DEADLOCK (TRUE|FALSE)\nINVARIANTS\n((?:  \w+\n)+)\n\z/s, text) do
      [_, model, deadlock, invariants] -> {model, deadlock, String.split(invariants)}
      _ -> nil
    end
  end

  def valid?("outcomes.cfg", _main, raw), do: not match?({:error, _}, Output.parse(raw).outcome)

  def valid?("witness.cfg", main, raw) do
    with [{first, _} | _] <- Output.printed(main, "GLA_TERMINAL"),
         [{^first, _}] <- Output.printed(raw, "GLA_FIRST"),
         %{outcome: {:invariant, "GlaCheck_one_outcome"}, trace: [_ | _]} <- Output.parse(raw) do
      true
    else
      _ -> false
    end
  end
end
