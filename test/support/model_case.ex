defmodule GlaPlus.ModelCase do
  @moduledoc "Helpers for tests that run scenarios through TLC."

  alias GlaPlus.TLC.Value

  @doc """
  Copies a fixture with textual replacements applied and its modules renamed
  from `Fix.` to `<prefix>.`, so the mutant can be compiled next to the
  original. Returns the new path.
  """
  def mutate(path, prefix, replacements) do
    source =
      Enum.reduce(replacements, File.read!(path), fn {from, to}, src ->
        unless String.contains?(src, from), do: raise("#{inspect(from)} not found in #{path}")
        String.replace(src, from, to)
      end)

    out = Path.join([GlaPlus.TLC.work_dir(), "mutants", "#{prefix}.ex"])
    File.mkdir_p!(Path.dirname(out))
    File.write!(out, String.replace(source, "Fix.", "#{prefix}."))
    out
  end

  @doc """
  Writes the BEAMs checked by the model to the peers' directory.
  Prepare the directory and runner with `TwoNodes.compile(dir, [])`
  or `ThreeNodes.compile(dir, [])` first.
  """
  def write_fixture(dir, file) do
    for {mod, bin} <- GlaPlus.Loader.compile_file(file) do
      File.write!(Path.join(dir, "#{mod}.beam"), bin)
    end

    :ok
  end

  @doc "Observe the clients' results without asking for a witness of a second outcome."
  def results(view), do: view.result

  @doc """
  Overlap independent trials on fresh pairs of nodes. Let all the pairs
  stop before raising an error from any one of them.
  """
  def peer_trials(count, run), do: parallel(List.duplicate(run, count))

  @doc """
  Search the model while the peers run the fixture compiled in setup_all.
  Wait for both, including peer cleanup, before propagating a failure.
  """
  def with_peers(check, trials) do
    [result, seen] = parallel([check, trials])
    {result, seen}
  end

  defp parallel(runs) do
    Task.async_stream(
      runs,
      fn run ->
        try do
          {:ok, run.()}
        catch
          kind, reason -> {:error, kind, reason, __STACKTRACE__}
        end
      end,
      max_concurrency: 3,
      timeout: :infinity
    )
    |> Enum.to_list()
    |> Enum.map(fn
      {:ok, {:ok, value}} -> value
      {:ok, {:error, kind, reason, stack}} -> :erlang.raise(kind, reason, stack)
      {:exit, reason} -> exit(reason)
    end)
  end

  @doc "Terminal observations as Elixir-syntax strings, sorted."
  def terminals(result), do: result.terminals |> Enum.map(&Value.plain/1) |> Enum.sort()

  @doc "Counter scenario for a server/client module pair and `n` clients."
  def counter(name, file, server, client, n, extra \\ %{}) do
    clients = for i <- 1..n, do: {:"c#{i}", {client, :increment, [{:pid, :srv}]}}

    Map.merge(
      %{
        name: name,
        files: [file],
        servers: [srv: {server, 0}],
        clients: clients,
        bounds: %{max_mailbox: n, min_int: 0, max_int: n},
        props: "scenarios/counter_props.tla",
        invariants: ["NoLostIncrement"],
        observe: true
      },
      extra
    )
  end
end
