defmodule GlaPlus.TLC do
  @moduledoc """
  Locates a JDK and the pinned `tla2tools.jar`, and runs TLC in a directory.
  """

  @jar_url "https://github.com/tlaplus/tlaplus/releases/download/v1.8.0/tla2tools.jar"
  @jar_sha256 "fdffef247f563ef6edbfd44958d2a82db79e7564e07cb673262d896353fa6713"

  @java_candidates [
    "/opt/homebrew/opt/openjdk@21/bin/java",
    "/opt/homebrew/opt/openjdk/bin/java",
    "/usr/local/opt/openjdk/bin/java"
  ]

  def work_dir, do: Path.join(File.cwd!(), "_gla")
  def jar_url, do: @jar_url
  def pinned_sha256, do: @jar_sha256

  # What is found once per VM: looking for Java starts a JVM, and the jar
  # is 4 MB to hash.
  defp once(key, fun) do
    case :persistent_term.get({__MODULE__, key}, nil) do
      nil ->
        value = fun.()
        :persistent_term.put({__MODULE__, key}, value)
        value

      value ->
        value
    end
  end

  defp sha256(path), do: :crypto.hash(:sha256, File.read!(path)) |> Base.encode16(case: :lower)

  @doc """
  Path of the TLC jar. On first use it is downloaded: to a temporary
  file, which becomes the jar only when its SHA-256 is the pinned one
  (a download that was cut short, or a page of a captive portal, is never
  run). `GLA_TLA2TOOLS` names a jar of your own, which is not checked.
  """
  def jar! do
    path = System.get_env("GLA_TLA2TOOLS") || Path.join([work_dir(), "tools", "tla2tools.jar"])

    unless File.exists?(path) do
      File.mkdir_p!(Path.dirname(path))
      tmp = path <> ".download"
      {out, code} = System.cmd("curl", ["-sSL", "-o", tmp, @jar_url], stderr_to_stdout: true)
      if code != 0, do: raise("could not download #{@jar_url}: #{out}")

      case sha256(tmp) do
        @jar_sha256 ->
          File.rename!(tmp, path)

        other ->
          File.rm(tmp)

          raise "the download of #{@jar_url} has SHA-256 #{other}, not the pinned #{@jar_sha256}; nothing was installed"
      end
    end

    path
  end

  def jar_sha256, do: once({:jar_sha256, jar!()}, fn -> sha256(jar!()) end)

  @doc "A `java` executable of version 11 or newer. Set GLA_JAVA to override."
  def java!, do: once(:java, &find_java/0)

  defp find_java do
    candidates =
      [System.get_env("GLA_JAVA")] ++
        @java_candidates ++
        [
          System.get_env("JAVA_HOME") && Path.join(System.get_env("JAVA_HOME"), "bin/java"),
          System.find_executable("java")
        ]

    Enum.find(candidates, fn path ->
      path && File.exists?(path) && java_major(path) >= 11
    end) || raise "no Java 11+ found; set GLA_JAVA to a java executable"
  end

  def java_version(path), do: once({:java_version, path}, fn -> read_java_version(path) end)

  defp read_java_version(path) do
    {out, _} = System.cmd(path, ["-version"], stderr_to_stdout: true)

    case Regex.run(~r/version "([^"]+)"/, out) do
      [_, v] -> v
      _ -> "unknown"
    end
  end

  defp java_major(path) do
    case String.split(java_version(path), ".") do
      ["1", minor | _] -> String.to_integer(minor)
      [major | _] -> major |> Integer.parse() |> elem(0)
    end
  rescue
    _ -> 0
  end

  @doc """
  Runs TLC on `MC.tla` in `dir` with the given config file name.

  Returns `{status, output}` where status is `:finished` or `:timeout`.
  """
  def run(dir, opts \\ []) do
    config = Keyword.get(opts, :config, "MC.cfg")
    timeout = Keyword.get(opts, :timeout, 300)
    workers = Keyword.get(opts, :workers, 1)
    meta = Path.join(dir, "states_" <> Path.rootname(config))
    File.rm_rf!(meta)

    java_args = [
      "-XX:+UseParallelGC",
      # a long stretch of pure code is one deeply nested expression
      "-Xss1g",
      "-cp",
      jar!(),
      "tlc2.TLC",
      "-noGenerateSpecTE",
      "-workers",
      to_string(workers),
      "-metadir",
      meta,
      "-config",
      config,
      "MC.tla"
    ]

    # `alarm` makes the OS kill TLC after the timeout; exit status 142.
    {out, code} =
      System.cmd(
        "perl",
        ["-e", "alarm shift; exec @ARGV", to_string(timeout), java!() | java_args],
        cd: dir,
        stderr_to_stdout: true
      )

    File.rm_rf!(meta)
    File.write!(Path.join(dir, Path.rootname(config) <> ".out"), out)
    {if(code == 142, do: :timeout, else: :finished), out}
  end
end
