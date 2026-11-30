defmodule GlaPlus.RunDir do
  @moduledoc """
  Assembles a directory TLC can run in: the static runtime modules from
  `priv/tla`, the model's own files, a root module `MC` and its configs.
  """

  @doc """
  `files` are paths to copy; `texts` is a map of file name to content.
  Returns the directory.
  """
  def prepare(name, files, texts \\ %{}) do
    unless name =~ ~r/^[A-Za-z0-9][A-Za-z0-9_-]*$/,
      do: raise(ArgumentError, "bad run name #{inspect(name)}")

    dir = Path.join([GlaPlus.TLC.work_dir(), "runs", name])
    File.rm_rf!(dir)
    File.mkdir_p!(dir)

    for path <- Path.wildcard(Path.join(priv(), "tla/*.tla")) ++ files do
      File.cp!(path, Path.join(dir, Path.basename(path)))
    end

    for {file, text} <- texts, do: File.write!(Path.join(dir, file), text)
    dir
  end

  # GLA_PRIV points at another copy of the runtime files, for working on
  # them while a check that uses the real ones is running.
  def priv do
    case System.get_env("GLA_PRIV") || :code.priv_dir(:gla_plus) do
      dir when is_binary(dir) ->
        dir

      {:error, _} ->
        Path.join(File.cwd!(), "priv")

      dir ->
        to_string(dir)
    end
  end

  @doc """
  Root module: extends the property module (or the kernel), adds the
  terminal probe, and defines the integer bounds (TLC config files cannot
  hold negative numbers, so the config substitutes these definitions).
  """
  def root(extends, observe, bounds, extra \\ "", last \\ "") do
    # `observe`: the TLA+ expression that a finished run is reported
    # with (true: the property module's TerminalObs), or nothing
    obs = if observe == true, do: "TerminalObs", else: observe

    probe =
      if obs,
        # (ended: not the instant between a death and its consequences,
        # nor a moment at which a timer can still fire)
        do: "GlaObs == #{obs}\nGlaTerminalProbe == Ended => PrintT(<<\"GLA_TERMINAL\", GlaObs>>)",
        else: "GlaTerminalProbe == TRUE"

    """
    --------------------------------- MODULE MC ---------------------------------
    EXTENDS #{extends}
    #{extra}
    #{probe}
    GlaMinInt == #{bounds.min_int}
    GlaMaxInt == #{bounds.max_int}
    GlaMaxMailbox == #{bounds.max_mailbox}
    GlaMaxTimerFires == #{Map.get(bounds, :max_timer_fires, 2)}
    GlaMaxStack == #{Map.get(bounds, :max_stack, 16)}
    GlaMaxCallTimeouts == #{Map.get(bounds, :max_call_timeouts, 0)}
    #{last}
    =============================================================================
    """
  end

  @doc "Config lines for the bounds defined by `root/3`."
  def bound_constants,
    do:
      [MinInt: "<- GlaMinInt", MaxInt: "<- GlaMaxInt", MaxMailbox: "<- GlaMaxMailbox"] ++
        [
          MaxTimerFires: "<- GlaMaxTimerFires",
          MaxStack: "<- GlaMaxStack",
          MaxCallTimeouts: "<- GlaMaxCallTimeouts"
        ]

  @doc "A TLC config. `constants` is a keyword list of name to text."
  def cfg(constants, invariants, properties \\ []) do
    """
    CONSTANTS
    #{Enum.map_join(constants, "\n", fn
      {k, "<- " <> _ = v} -> "  #{k} #{v}"
      {k, v} -> "  #{k} = #{v}"
    end)}
    INIT Init
    NEXT Next
    VIEW view
    CHECK_DEADLOCK TRUE
    INVARIANTS
    #{Enum.map_join(invariants, "\n", &("  " <> &1))}
    #{if properties == [], do: "", else: "PROPERTIES\n" <> Enum.map_join(properties, "\n", &("  " <> &1))}
    """
  end
end
