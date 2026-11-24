defmodule GlaPlus.Upstream do
  @moduledoc """
  Pinned checkouts of open-source projects that tests run against,
  unmodified. Cloned and compiled on first use into `_gla/upstream`.
  """

  @pins %{
    # the revision the Phoenix.Tracker finding (T1) was reported against
    phoenix_pubsub: {"https://github.com/phoenixframework/phoenix_pubsub.git", "8ebb24e"}
  }

  @doc "The `ebin` directory of the project's compiled application."
  def ebin(project) do
    {url, rev} = Map.fetch!(@pins, project)
    dir = Path.join([GlaPlus.TLC.work_dir(), "upstream", "#{project}-#{rev}"])
    ebin = Path.join([dir, "_build", "dev", "lib", to_string(project), "ebin"])

    unless File.dir?(ebin) do
      File.mkdir_p!(Path.dirname(dir))
      File.rm_rf!(dir)
      run!("git", ["clone", "-q", url, dir], File.cwd!())
      run!("git", ["checkout", "-q", rev], dir)
      # only the application itself: no deps are needed to compile it
      run!("mix", ["compile", "--no-deps-check"], dir, [{"MIX_ENV", "dev"}])
    end

    Code.prepend_path(ebin)
    ebin
  end

  def revision(project), do: @pins |> Map.fetch!(project) |> elem(1)

  @doc """
  The `ebin` of a patched copy of the project: `edit` receives the path of
  the copy and changes its sources. The copy is never put on the code path,
  so the original stays the version loaded in this VM.
  """
  def patched_ebin(project, name, edit) do
    {_url, rev} = Map.fetch!(@pins, project)
    _ = ebin(project)
    source = Path.join([GlaPlus.TLC.work_dir(), "upstream", "#{project}-#{rev}"])
    dir = source <> "-" <> name
    ebin = Path.join([dir, "_build", "dev", "lib", to_string(project), "ebin"])

    unless File.dir?(ebin) do
      File.rm_rf!(dir)
      File.mkdir_p!(dir)

      for entry <- ["lib", "mix.exs"],
          do: File.cp_r!(Path.join(source, entry), Path.join(dir, entry))

      edit.(dir)
      run!("mix", ["compile", "--no-deps-check"], dir, [{"MIX_ENV", "dev"}])
    end

    ebin
  end

  defp run!(cmd, args, dir, env \\ []) do
    {out, code} = System.cmd(cmd, args, cd: dir, stderr_to_stdout: true, env: env)
    if code != 0, do: raise("#{cmd} #{Enum.join(args, " ")} failed in #{dir}:\n#{out}")
  end
end
