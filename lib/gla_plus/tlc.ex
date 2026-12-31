defmodule GlaPlus.TLC do
  @moduledoc """
  Locates a JDK and the pinned `tla2tools.jar`, and runs TLC in a directory.
  """

  # The last release whose file does not change: what is at v1.8.0 is
  # built again every night, so a digest of it cannot be pinned (the one
  # pinned here before could not be downloaded a week later). A newer
  # TLC of your own: GLA_TLA2TOOLS.
  @jar_url "https://github.com/tlaplus/tlaplus/releases/download/v1.7.4/tla2tools.jar"
  @jar_sha256 "936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88"

  @java_candidates [
    "/opt/homebrew/opt/openjdk@21/bin/java",
    "/opt/homebrew/opt/openjdk/bin/java",
    "/usr/local/opt/openjdk/bin/java"
  ]

  # HotSpot's second compiler, at a hundred times its usual thresholds.
  # A small check runs for a second or two, and a third of its CPU time
  # went into compiling TLC's parser for speed it had no time to use. A
  # check of a minute gets to the same code a second or two later. (No
  # limits as with TieredStopAtLevel=1, which makes a long check much
  # slower.) Checked with Java 17, 21 and 27.
  @late_c2 [
    "-XX:Tier4InvocationThreshold=500000",
    "-XX:Tier4MinInvocationThreshold=60000",
    "-XX:Tier4CompileThreshold=1500000",
    "-XX:Tier4BackEdgeThreshold=4000000"
  ]

  # The modules and what TLC prints are UTF-8 whatever the locale is. In
  # an ASCII one Java read and wrote every other character as "?", and two
  # atoms were one. (sun.stdout: Java before 18.)
  @utf8 for name <- ~w(file stdout stderr sun.stdout sun.stderr),
            do: "-D#{name}.encoding=UTF-8"

  # The JVM must not outlive who started it: a caller that is killed, or
  # a VM that ends, does not get to the timeout in collect/5. A port is
  # closed in both cases, which is the end of the watcher's input; TLC
  # itself reads none. `exec`: the process id of the port is the JVM's.
  # OTP makes the port's program the leader of a process group, and the
  # watcher is in that group: while it runs, the number it kills belongs
  # to no other process.
  @watcher ~S"""
  while read -r _; do :; done
  kill -s KILL "$1"
  """
  @watched ~S"""
  exec 3<&0
  /bin/sh -c "$1" watcher "$$" <&3 3<&- >/dev/null 2>&1 &
  shift
  exec "$@" </dev/null 3<&-
  """

  alias GlaPlus.TLC.FollowUp

  # One bounded group of inputs, or one check with its optional second BFS.
  # Closing it also ends a JVM waiting for a request that never came.
  @doc false
  def with_follow_up(dir, fun) do
    Process.put({FollowUp, dir}, :start)
    fun.()
  after
    close_follow_up(dir)
  end

  defp close_follow_up(dir) do
    case Process.delete({FollowUp, dir}) do
      {port, tmp, _main} ->
        forget(port)
        remove!(tmp)

      _ ->
        :ok
    end
  end

  @doc "Where runs are written: `_gla` in the directory the check is run from."
  @spec work_dir() :: Path.t()
  def work_dir, do: Path.join(File.cwd!(), "_gla")

  @doc "The address the pinned jar is downloaded from."
  @spec jar_url() :: String.t()
  def jar_url, do: @jar_url

  @doc "The SHA-256 a downloaded jar must have."
  @spec pinned_sha256() :: String.t()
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
  Path of the TLC jar: `GLA_TLA2TOOLS` if set (a jar of your own, which
  is not checked), else `_gla/tools/tla2tools.jar` of the project if
  there is one and it is the pinned release (its SHA-256 is compared;
  another jar there is passed over), else the pinned release in the user's cache directory.
  That one is downloaded on first use: to a temporary file, which
  becomes the jar only when its SHA-256 is the pinned one (a download
  that was cut short, or a page of a captive portal, is never run).
  """
  @spec jar!() :: Path.t()
  def jar! do
    local = Path.join([work_dir(), "tools", "tla2tools.jar"])

    cond do
      # (Java runs in the directory of the run, not in this one)
      path = System.get_env("GLA_TLA2TOOLS") ->
        Path.expand(path)

      # (a project's own copy, if it is the pinned release: any other
      # jar has to be asked for by name)
      File.exists?(local) and once(:local_jar_pinned, fn -> sha256(local) == @jar_sha256 end) ->
        local

      true ->
        once(:jar_path, &cached_jar!/0)
    end
  end

  # One jar for all projects of the user, in the cache directory of the
  # system (~/Library/Caches/gla_plus, ~/.cache/gla_plus, ...).
  defp cached_jar! do
    path =
      Path.join(to_string(:filename.basedir(:user_cache, ~c"gla_plus")), "tla2tools-1.7.4.jar")

    unless File.exists?(path) and sha256(path) == @jar_sha256 do
      File.mkdir_p!(Path.dirname(path))
      tmp = path <> ".download.#{System.unique_integer([:positive])}"
      download!(@jar_url, tmp)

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

  # With OTP's own HTTP client and the certificates of the system: no
  # curl. What arrives is run only if its SHA-256 is the pinned one.
  defp download!(url, to, tries \\ 3) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)

    ssl = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      depth: 4,
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    request = {String.to_charlist(url), [{~c"user-agent", ~c"gla_plus"}]}
    http = [ssl: ssl, autoredirect: true, timeout: 120_000]

    # (the whole body in memory, a few megabytes: with `stream:` httpc
    # writes the body of the redirect into the file)
    case :httpc.request(:get, request, http, body_format: :binary) do
      {:ok, {{_, 200, _}, _headers, body}} ->
        File.write!(to, body)

      # (the server of the release has its bad moments)
      _ when tries > 1 ->
        Process.sleep(5_000)
        download!(url, to, tries - 1)

      other ->
        problem =
          case other do
            {:ok, {{_, status, _}, _, _}} -> "HTTP status #{status}"
            {:error, reason} -> inspect(reason)
          end

        raise "could not download #{url}: #{problem}. " <>
                "Download it yourself and set GLA_TLA2TOOLS to its path."
    end
  end

  # TLC after 1.7 writes a specification of the error trace next to the
  # model unless it is told not to; 1.7 does not know the option. (The
  # pinned release is 1.7.4: no JVM is started to ask it.)
  defp no_spec_te do
    once({:no_spec_te, jar!()}, fn ->
      if jar_sha256() != @jar_sha256 and tlc_help() =~ "noGenerateSpecTE",
        do: ["-noGenerateSpecTE"],
        else: []
    end)
  end

  defp tlc_help do
    {out, _} = cmd(java!(), ["-cp", jar!(), "tlc2.TLC", "-h"], stderr_to_stdout: true)
    out
  end

  # (System.cmd/3 is linked to its port)
  @doc false
  def cmd(program, args, opts),
    do: GlaPlus.Loader.apart(fn -> System.cmd(program, args, opts) end)

  @doc "The SHA-256 of the jar in use."
  @spec jar_sha256() :: String.t()
  def jar_sha256, do: once({:jar_sha256, jar!()}, fn -> sha256(jar!()) end)

  @doc "A `java` executable of version 11 or newer. Set GLA_JAVA to override."
  @spec java!() :: Path.t()
  def java!, do: once(:java, &find_java/0)

  defp find_java do
    candidates =
      [System.get_env("GLA_JAVA")] ++
        @java_candidates ++
        [
          System.get_env("JAVA_HOME") && Path.join(System.get_env("JAVA_HOME"), "bin/java"),
          System.find_executable("java")
        ]

    candidates
    |> Enum.map(&(&1 && Path.expand(&1)))
    |> Enum.find(fn path -> path && File.exists?(path) && java_major(path) >= 11 end) ||
      raise "no Java 11+ found; set GLA_JAVA to a java executable"
  end

  @spec java_version(Path.t()) :: String.t()
  def java_version(path), do: once({:java_version, path}, fn -> read_java_version(path) end)

  defp read_java_version(path) do
    {out, _} = cmd(path, ["-version"], stderr_to_stdout: true)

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
  `module:` is another root module than `MC.tla`.
  `simulate: [runs: n, depth: d, seed: s]` runs it in simulation mode.

  Returns `{status, output}` where status is `:finished` or `:timeout`.
  """
  @spec run(Path.t(), keyword()) :: {:finished | :timeout, String.t()}
  def run(dir, opts \\ []) do
    config = Keyword.get(opts, :config, "MC.cfg")

    case System.get_env("GLA_PHASES") do
      nil -> run_config(dir, config, opts)
      path -> GlaPlus.Profile.record(path, dir, config, fn -> run_config(dir, config, opts) end)
    end
  end

  defp run_config(dir, config, opts) do
    timeout = Keyword.get(opts, :timeout, 300)

    {session, index} = opts[:input] || {dir, 1}

    result =
      case {opts[:input], Process.get({FollowUp, session})} do
        {{group, i}, _} when config == "MC.cfg" ->
          shared_input(group, i, opts, timeout) || launch(dir, config, opts, timeout, false)

        {nil, :start} when config == "MC.cfg" ->
          Process.delete({FollowUp, dir})
          launch(dir, config, opts, timeout, true)

        {_, {port, tmp, main}} when config in ["outcomes.cfg", "witness.cfg"] ->
          follow(port, tmp, main, dir, config, index, timeout) ||
            launch(dir, config, opts, timeout, false)

        _ ->
          launch(dir, config, opts, timeout, false)
      end

    # collect/5 kills a timed-out JVM. Drop its session immediately, also
    # when the timed-out request was a follow-up between grouped inputs.
    if match?({:timeout, _}, result), do: close_follow_up(session)

    GlaPlus.Profile.phase(:result)
    File.write!(Path.join(dir, Path.rootname(config) <> ".out"), elem(result, 1))
    result
  end

  # A JVM that failed to start, exited early, or lost its place cannot
  # serve the rest of the group. Use the original files from then on.
  defp shared_input(group, i, opts, timeout) do
    result =
      case Process.get({FollowUp, group}) do
        :start when i == 1 -> launch(group, "MC.cfg", opts, timeout, true)
        {port, tmp, _} -> request(port, tmp, "MC.cfg", "input #{i}", timeout)
        _ -> nil
      end

    case result do
      {:timeout, _} ->
        result

      {:finished, raw} ->
        if (i == 1 or String.starts_with?(raw, "GLA input #{i}\n")) and
             not match?({:error, _}, GlaPlus.TLC.Output.outcome(raw)) do
          if i > 1 do
            {port, tmp, _} = Process.get({FollowUp, group})
            Process.put({FollowUp, group}, {port, tmp, raw})
          end

          result
        else
          close_follow_up(group)
          nil
        end

      nil ->
        close_follow_up(group)
        nil
    end
  end

  defp follow(port, tmp, main, dir, config, index, timeout) do
    with data when is_binary(data) <- FollowUp.request(dir, config),
         {status, raw} <- request(port, tmp, config, "follow #{index}\n" <> data, timeout),
         true <- status == :timeout or FollowUp.valid?(config, main, raw) do
      {status, raw}
    else
      _ -> nil
    end
  end

  defp request(port, tmp, config, data, timeout) do
    if info = Port.info(port, :os_pid) do
      {:os_pid, os_pid} = info
      GlaPlus.Profile.phase({:tlc, config, :initial})
      File.write!(Path.join(tmp, "request"), data)
      File.rename!(Path.join(tmp, "request"), Path.join(tmp, "ready"))
      deadline = System.monotonic_time(:millisecond) + timeout * 1000

      case collect(port, os_pid, deadline, []) do
        {out, code} when code in [:timeout, :finished] -> {code, out}
        _ -> nil
      end
    end
  end

  defp launch(dir, config, opts, timeout, share) do
    GlaPlus.Profile.phase({:tlc, config, :launch})
    workers = Keyword.get(opts, :workers, 1)
    meta = Path.join(dir, "states_" <> Path.rootname(config))
    File.rm_rf!(meta)

    # TLC 1.7 unpacks its standard modules into the JVM's temporary
    # directory and removes them when it ends: two runs at the same time
    # (two test VMs, two shells) took each other's files away ("Cannot
    # find source file for module Naturals"). Every run gets its own, of
    # a new name: the JVM of the run before may still be removing its.
    tmp = Path.expand("#{meta}_tmp#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)

    # GLA_JAVA_OPTS: more options for the JVM, e.g. "-Xmx8g" where
    # its default heap (a quarter of the machine's memory) is too
    # small for a large model
    java_args =
      [
        "-Djava.io.tmpdir=#{tmp}",
        "-XX:+UseParallelGC"
      ] ++
        gc_threads(workers) ++
        @late_c2 ++
        @utf8 ++
        String.split(System.get_env("GLA_JAVA_OPTS") || "") ++
        [
          # a long stretch of pure code is one deeply nested expression
          "-Xss1g",
          "-cp",
          classpath(dir, config, tmp, opts, share)
        ] ++
        if(share, do: ["FollowUp", tmp], else: ["tlc2.TLC"]) ++
        no_spec_te() ++
        simulate(Keyword.get(opts, :simulate)) ++
        [
          "-workers",
          to_string(workers),
          # TLC takes a fingerprint function at random otherwise, and which
          # run without an end it reports for `eventually:` depends on it
          # (the tests ask for others)
          "-fp",
          to_string(Keyword.get(opts, :fingerprint, 0)),
          "-metadir",
          meta,
          "-config",
          config,
          Keyword.get(opts, :module, "MC.tla")
        ]

    # A port of our own instead of System.cmd/3: after the timeout the
    # JVM is killed by its process id.
    {program, args} =
      case :os.type() do
        {:win32, _} -> {java!(), java_args}
        _ -> {"/bin/sh", ["-c", @watched, "gla.tlc", @watcher, java!() | java_args]}
      end

    port =
      Port.open({:spawn_executable, program}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        :hide,
        args: args,
        cd: dir
      ])

    {:os_pid, os_pid} = Port.info(port, :os_pid)
    deadline = System.monotonic_time(:millisecond) + timeout * 1000
    {out, code} = collect(port, os_pid, deadline, [])

    if share and code == :finished do
      Process.put({FollowUp, dir}, {port, tmp, out})
    else
      forget(port)
      remove!(tmp)
    end

    remove!(meta)
    {if(code == :timeout, do: :timeout, else: :finished), out}
  end

  # Keep the source in the module so a change also invalidates cached checks.
  @fp_java Path.join([__DIR__, "..", "..", "priv", "java", "MC.java"])
  @external_resource @fp_java
  @fp_source File.read!(@fp_java)

  @follow_java Path.join([__DIR__, "..", "..", "priv", "java", "follow", "MC.java"])
  @external_resource @follow_java
  @follow_source File.read!(@follow_java)

  # TLC discovers operator overrides by module name on the class path.
  # Compile once per VM, then put the classes in each run's private directory.
  defp classpath(dir, config, tmp, opts, share) do
    jar = jar!()
    separator = if match?({:win32, _}, :os.type()), do: ";", else: ":"

    # Java splits classpath entries even inside a quoted argument. Both
    # java and javac run in dir, so use relative paths for files under
    # tmp. A project-local jar can contain the separator as well.
    jar =
      if String.contains?(jar, separator) do
        copy = Path.join(tmp, "tla2tools.jar")
        File.cp!(jar, copy)
        Path.relative_to(copy, Path.expand(dir))
      else
        jar
      end

    if share or
         (System.get_env("GLA_FAST_FP") == "1" and is_nil(opts[:simulate]) and
            File.read!(Path.join(dir, config)) =~ "VIEW GlaFpView") do
      if jar_sha256() != @jar_sha256,
        do: raise("GLA_FAST_FP needs the pinned TLC 1.7.4 jar")

      classes = Path.join(tmp, "classes")
      File.mkdir!(classes)

      source = if share, do: @follow_source, else: @fp_source

      for {file, bytes} <-
            once({:classes, source}, fn -> compile_helper(jar, classes, source, dir) end),
          do: File.write!(Path.join(classes, file), bytes)

      Enum.join([jar, Path.relative_to(classes, Path.expand(dir))], separator)
    else
      jar
    end
  rescue
    error ->
      remove!(tmp)
      reraise error, __STACKTRACE__
  end

  defp compile_helper(jar, classes, code, dir) do
    compiler =
      Path.join(
        Path.dirname(java!()),
        if(match?({:win32, _}, :os.type()), do: "javac.exe", else: "javac")
      )

    unless File.regular?(compiler),
      do: raise("GLA_FAST_FP needs javac next to the selected java executable")

    source = Path.join(Path.dirname(classes), "MC.java")
    File.write!(source, code)
    args = ["--release", "11", "-proc:none", "-cp", jar, "-d", classes, source]

    case cmd(compiler, args, cd: dir, stderr_to_stdout: true) do
      {_, 0} ->
        for file <- File.ls!(classes), do: {file, File.read!(Path.join(classes, file))}

      {output, _} ->
        raise "compiling the TLC helper failed: #{output}"
    end
  end

  # (one worker makes garbage for two threads at most; by default there
  # is one for nearly every core)
  defp gc_threads(1), do: ["-XX:ParallelGCThreads=2"]
  defp gc_threads(_workers), do: []

  # TLC's simulation mode: `runs` random behaviours (num=, the total over
  # all workers), each of at most `depth` steps, from `seed`.
  defp simulate(nil), do: []

  defp simulate(opts) do
    [
      "-simulate",
      "num=#{Keyword.fetch!(opts, :runs)}",
      "-depth",
      to_string(Keyword.fetch!(opts, :depth)),
      "-seed",
      to_string(Keyword.fetch!(opts, :seed))
    ]
  end

  # (`last`: the end of what was read, enough for TLC's last line)
  defp collect(port, os_pid, deadline, acc, last \\ "") do
    left = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^port, {:data, data}} ->
        GlaPlus.Profile.output(last, data)
        acc = [acc | data]
        last = binary_slice(last <> data, -200..-1//1)

        if String.match?(last, ~r/(^|\n)Finished in [^\n]*\n\z/) do
          # The last line of a run, whatever its result. The JVM then takes
          # 0.4 s to exit, doing nothing: it gives a thread that waits for
          # connections (TLC's set of fingerprints is an object for remote
          # calls) time to come back. That is a quarter of a small check,
          # so the caller closes the port here or after its second search.
          # An output without the line ends with the JVM.
          {IO.iodata_to_binary(acc), :finished}
        else
          collect(port, os_pid, deadline, acc, last)
        end

      {^port, {:exit_status, code}} ->
        {IO.iodata_to_binary(acc), code}
    after
      left ->
        kill(os_pid)

        # (what it still had to say, and its end)
        receive do
          {^port, {:exit_status, _}} -> :ok
        after
          5000 -> :ok
        end

        flush(port)
        {IO.iodata_to_binary(acc), :timeout}
    end
  end

  # (the JVM removes its files too as it ends, and one that is gone in the
  # middle of this leaves a directory that is not empty)
  defp remove!(dir, tries \\ 50) do
    case File.rm_rf(dir) do
      {:ok, _} ->
        :ok

      {:error, _, _} when tries > 0 ->
        Process.sleep(20)
        remove!(dir, tries - 1)

      _ ->
        File.rm_rf!(dir)
    end
  end

  # Nothing of the port is left with the caller: neither messages nor, if
  # the caller traps exits, the {:EXIT, port, :normal} of its end.
  defp forget(port) do
    Process.unlink(port)
    close(port)
    flush(port)

    receive do
      {:EXIT, ^port, _} -> :ok
    after
      0 -> :ok
    end
  end

  # (it may have ended just now)
  defp close(port) do
    Port.close(port)
  rescue
    ArgumentError -> true
  end

  defp flush(port) do
    receive do
      {^port, _} -> flush(port)
    after
      0 -> :ok
    end
  end

  defp kill(os_pid) do
    case :os.type() do
      {:win32, _} ->
        cmd("taskkill", ["/F", "/T", "/PID", "#{os_pid}"], stderr_to_stdout: true)

      _ ->
        cmd("kill", ["-9", "#{os_pid}"], stderr_to_stdout: true)
    end
  end
end
