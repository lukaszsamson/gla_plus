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
    dir = Path.join([GlaPlus.TLC.work_dir(), "runs", name])
    File.rm_rf!(dir)
    File.mkdir_p!(dir)

    for path <- Path.wildcard(Path.join(priv(), "tla/*.tla")) ++ files do
      File.cp!(path, Path.join(dir, Path.basename(path)))
    end

    for {file, text} <- texts, do: File.write!(Path.join(dir, file), text)
    dir
  end

  def priv, do: Path.join(File.cwd!(), "priv")

  @doc "Root module: extends the property module (or the kernel) and adds the terminal probe."
  def root(extends, observe?) do
    probe =
      if observe?,
        do: "GlaTerminalProbe == Terminal => PrintT(<<\"GLA_TERMINAL\", TerminalObs>>)\n",
        else: "GlaTerminalProbe == TRUE\n"

    """
    --------------------------------- MODULE MC ---------------------------------
    EXTENDS #{extends}
    #{probe}=============================================================================
    """
  end

  @doc "A TLC config. `constants` is a keyword list of name to text."
  def cfg(constants, invariants) do
    """
    CONSTANTS
    #{Enum.map_join(constants, "\n", fn {k, v} -> "  #{k} = #{v}" end)}
    INIT Init
    NEXT Next
    VIEW view
    CHECK_DEADLOCK TRUE
    INVARIANTS
    #{Enum.map_join(invariants, "\n", &("  " <> &1))}
    """
  end
end
