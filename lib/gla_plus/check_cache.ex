defmodule GlaPlus.CheckCache do
  @moduledoc false

  alias GlaPlus.{Loader, TLC}

  # Direct-mapped slots bound disk use without a shared index or a lock.
  # A collision or a torn entry is a miss. Keep TLC's text, never a saved
  # verdict: Check still parses the observations and checks the budgets.
  @slots 64
  @limit 4 * 1024 * 1024

  def key(dir, scenario) do
    generated =
      for file <- Enum.sort(File.ls!(dir)), do: {file, digest(Path.join(dir, file))}

    inputs = for file <- scenario.files, do: {file, digest(file)}
    modules = for m <- scenario.modules, do: {m, Loader.beam_digest(m, scenario.ebin)}

    tools = {
      System.version(),
      :erlang.system_info(:system_version),
      TLC.java!(),
      TLC.java_version(TLC.java!()),
      digest(TLC.jar!()),
      for(
        var <- ~w(GLA_JAVA_OPTS JAVA_TOOL_OPTIONS JDK_JAVA_OPTIONS _JAVA_OPTIONS),
        do: System.get_env(var)
      ),
      for(m <- [__MODULE__, GlaPlus.Check, TLC, TLC.Output], do: m.module_info(:md5))
    }

    :crypto.hash(
      :sha256,
      :erlang.term_to_binary({scenario, inputs, modules, generated, tools}, [:deterministic])
    )
  end

  defp digest(path), do: :crypto.hash(:sha256, File.read!(path))

  defp slot(<<byte, _::binary>>) do
    Path.join([TLC.work_dir(), "passes", "#{rem(byte, @slots)}.out"])
  end

  def fetch(nil), do: :miss

  def fetch(key) do
    path = slot(key)

    with {:ok, %{type: :regular, size: size}} when size <= @limit + 32 <- File.lstat(path),
         {:ok, <<checksum::binary-size(32), raw::binary>>} <- File.read(path),
         true <- checksum == :crypto.hash(:sha256, [key, raw]) do
      {:ok, raw}
    else
      _ -> :miss
    end
  end

  # ("live" is the check of `eventually:` done again with fewer states; what
  # is kept is its output)
  def store(key, %{kind: :pass, exhaustive: true, stats: %{tlc_runs: [{"MC", _} | more]}}, raw)
      when is_binary(key) and byte_size(raw) <= @limit and
             (more == [] or (length(more) == 1 and elem(hd(more), 0) == "live")) do
    path = slot(key)
    tmp = "#{path}.#{System.pid()}.#{System.unique_integer([:positive])}"
    data = [:crypto.hash(:sha256, [key, raw]), raw]

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(tmp, data, [:exclusive]),
         :ok <- File.rename(tmp, path) do
      :ok
    else
      _ ->
        File.rm(tmp)
        :ok
    end
  end

  def store(_, _, _), do: :ok
end
