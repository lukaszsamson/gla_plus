defmodule GlaPlus.RunDir do
  @moduledoc """
  Assembles a directory TLC can run in: the static runtime modules from
  `priv/tla`, the model's own files, a root module `MC` and its configs.
  """

  @doc """
  `files` are paths to copy; `texts` is a map of file name to content.
  Returns the directory.

  Each run has a directory of its own, `_gla/runs/NAME.OSPID-N`, so that
  two checks with the same name at the same time (two tasks, two `mix
  gla.check`) do not write into, or delete, each other's. `_gla/runs/NAME`
  is a link to the latest (see `latest/1`), so a run is found by its
  name as before.

  The directories of earlier runs of the name are deleted here, except
  those that may still be in use: of a process of this VM that is alive
  and is not the caller (a check running beside this one), or of another
  OS process that is running. So a process that checks one scenario again
  and again keeps one directory, as it did when the directory was
  `_gla/runs/NAME` itself.
  """
  def prepare(name, files, texts \\ %{}) do
    unless name =~ ~r/^[A-Za-z0-9][A-Za-z0-9_-]*$/,
      do: raise(ArgumentError, "bad run name #{inspect(name)}")

    runs = Path.join(GlaPlus.TLC.work_dir(), "runs")
    File.mkdir_p!(runs)
    base = "#{name}.#{System.pid()}-#{System.unique_integer([:positive])}"
    dir = Path.join(runs, base)

    # (taken before anything is deleted, so that a run beside this one
    # does not take this directory for an old one)
    own(dir)
    prune(runs, name, dir)
    File.mkdir_p!(dir)

    for path <- Path.wildcard(Path.join(priv(), "tla/*.tla")) ++ files do
      File.cp!(path, Path.join(dir, Path.basename(path)))
    end

    for {file, text} <- texts, do: File.write!(Path.join(dir, file), text)
    link_latest(runs, name, base)
    dir
  end

  @doc """
  `_gla/runs/NAME` for the directory of a run of NAME if that link is to
  it (it is the latest run of its name), else the directory itself: the
  path to show a person.
  """
  @spec latest(Path.t()) :: Path.t()
  def latest(dir) do
    case Regex.run(~r/^(.+)\.\d+-\d+$/, Path.basename(dir)) do
      [_, name] ->
        link = Path.join(Path.dirname(dir), name)
        if File.read_link(link) == {:ok, Path.basename(dir)}, do: link, else: dir

      nil ->
        dir
    end
  end

  # The owners of the run directories of this VM: dir => pid.
  @owners GlaPlus.RunDir.Owners

  defp own(dir) do
    caller = self()
    owners(&Map.put(&1, dir, caller))
  end

  # (a process of its own that lives as long as the VM, started by the
  # first run)
  defp owners(update) do
    agent =
      case Agent.start(fn -> %{} end, name: @owners) do
        {:ok, pid} -> pid
        {:error, {:already_started, pid}} -> pid
      end

    Agent.update(agent, update)
  end

  defp prune(runs, name, mine) do
    me = System.pid()
    caller = self()
    pattern = ~r/^#{Regex.escape(name)}\.(\d+)-\d+$/
    {:ok, entries} = File.ls(runs)
    owners = Agent.get(@owners, & &1)

    old =
      for entry <- entries,
          [_, os_pid] <- [Regex.run(pattern, entry)],
          dir = Path.join(runs, entry),
          dir != mine,
          free?(os_pid, me, Map.get(owners, dir), caller),
          do: dir

    for dir <- old, do: File.rm_rf(dir)
    owners(&Map.drop(&1, old))
  end

  # (a directory of this VM is free when its owner has ended or is the
  # caller; one of another OS process when that process has ended)
  defp free?(os_pid, os_pid, owner, caller),
    do: owner == nil or owner == caller or not Process.alive?(owner)

  defp free?(os_pid, _me, _owner, _caller), do: not os_alive?(os_pid)

  defp os_alive?(os_pid) do
    case GlaPlus.TLC.cmd("kill", ["-0", os_pid], stderr_to_stdout: true) do
      {_, 0} -> true
      # (no such process; a process of another user is taken as running)
      {out, _} -> not (out =~ ~r/no such process/i)
    end
  rescue
    # (no kill: nothing of another process is deleted)
    _ -> true
  end

  # _gla/runs/NAME -> NAME.OSPID-N, replaced at once (a link renamed over
  # the old one); a directory there of a version before the links is
  # deleted first
  defp link_latest(runs, name, base) do
    link = Path.join(runs, name)
    tmp = Path.join(runs, ".#{base}.link")

    with {:ok, %File.Stat{type: :directory}} <- File.lstat(link),
         do: File.rm_rf(link)

    with :ok <- File.ln_s(base, tmp),
         :ok <- File.rename(tmp, link) do
      :ok
    else
      _ ->
        File.rm(tmp)
        :ok
    end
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
    #{last}#{fingerprint_view()}
    =============================================================================
    """
  end

  # The identity definition keeps the generated model runnable with TLC
  # alone. Only VIEW refers to the override. Properties still see plain values.
  defp fingerprint_view do
    if System.get_env("GLA_FAST_FP") == "1",
      do: "\nGlaCached(gla_view) == gla_view\nGlaFpView == GlaCached(view)",
      else: ""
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

  @doc """
  A TLC config. `constants` is a keyword list of name to text. `opts`:
  `next:` the next-state relation (default `Next`), `constraint:` a
  state constraint, `init:` the initial predicate (default `Init`),
  `deadlock: false` not to look for deadlocks, `view: false` for states
  with the variable `last` (what the step to it was) kept apart, or
  the name of another view.
  """
  def cfg(constants, invariants, properties \\ [], opts \\ []) do
    """
    CONSTANTS
    #{Enum.map_join(constants, "\n", fn
      {k, "<- " <> _ = v} -> "  #{k} #{v}"
      {k, v} -> "  #{k} = #{v}"
    end)}
    INIT #{Keyword.get(opts, :init, "Init")}
    NEXT #{Keyword.get(opts, :next, "Next")}
    #{if c = opts[:constraint], do: "CONSTRAINT #{c}", else: ""}
    #{view(opts)}
    CHECK_DEADLOCK #{if Keyword.get(opts, :deadlock, true), do: "TRUE", else: "FALSE"}
    INVARIANTS
    #{Enum.map_join(invariants, "\n", &("  " <> &1))}
    #{if properties == [], do: "", else: "PROPERTIES\n" <> Enum.map_join(properties, "\n", &("  " <> &1))}
    """
  end

  defp view(opts) do
    # (a name: the view of a check of its own, as GlaLiveView of step 201)
    case Keyword.get(opts, :view, true) do
      false -> ""
      true -> if System.get_env("GLA_FAST_FP") == "1", do: "VIEW GlaFpView", else: "VIEW view"
      name when is_binary(name) -> "VIEW #{name}"
    end
  end
end
