defmodule GlaPlus.Loader do
  @moduledoc """
  Compiles fixture files and extracts Core Erlang from BEAM debug info,
  the same way Lynx does.
  """

  # who holds the lock of compile_file/1, in the process that compiles
  @requester {__MODULE__, :requester}

  @doc """
  Compiles a source file and returns `[{module, beam_binary}]`.
  Modules compiled in memory have no `.beam` on disk, so the binaries are
  kept for later extraction.
  """
  @spec compile_file(Path.t()) :: [{module(), binary()}]
  def compile_file(path), do: compile_files([path])

  @doc false
  @spec compile_files([Path.t()]) :: [{module(), binary()}]
  def compile_files([]), do: []

  def compile_files(paths) do
    # Keep a macro provider and its callers together. A cache hit can
    # reload a module too. The compiler options and module names are
    # shared by the VM. Carry the requester through apart/1 so a file
    # can compile another file while holding the same lock.
    requester = Process.get(@requester, self())

    :global.trans(
      {{__MODULE__, :compile}, requester},
      fn ->
        apart(fn ->
          if requester != self(), do: Process.put(@requester, requester)
          {files, _} = Enum.map_reduce(paths, <<>>, &compile/2)
          List.flatten(files)
        end)
      end,
      [node()]
    )
  end

  defp compile(path, previous) do
    path = Path.expand(path)
    key = {__MODULE__, :source, path}
    bytes = File.read!(path)

    digest =
      if previous, do: :crypto.hash(:sha256, [previous, :erlang.term_to_binary(path), bytes])

    case :persistent_term.get(key, nil) do
      {^digest, mods} when is_binary(digest) -> {load(path, mods), digest}
      _ -> compile_once(path, key, digest, bytes)
    end
  end

  # Another path may have defined the same module in between.
  defp load(path, mods) do
    for {mod, bin} <- mods do
      if :persistent_term.get({__MODULE__, :beam, mod}, nil) != bin do
        :persistent_term.put({__MODULE__, :beam, mod}, bin)
        :code.load_binary(mod, to_charlist(path), bin)
      end
    end

    mods
  end

  @doc false
  # For something that links processes or ports to the process that asks
  # for it (Elixir's compiler, System.cmd/3): a caller that traps exits
  # would find an {:EXIT, _, :normal} of each in its mailbox. For such a
  # caller it runs in a process of its own.
  def apart(fun) do
    if Process.info(self(), :trap_exit) == {:trap_exit, true},
      do: in_process(fun),
      else: fun.()
  end

  defp in_process(fun) do
    {me, ref} = {self(), make_ref()}

    {pid, mon} =
      spawn_monitor(fn ->
        answer =
          try do
            {:ok, fun.()}
          catch
            kind, reason -> {:raise, kind, reason, __STACKTRACE__}
          end

        send(me, {ref, answer})
      end)

    receive do
      {^ref, answer} ->
        Process.demonitor(mon, [:flush])

        case answer do
          {:ok, value} -> value
          {:raise, kind, reason, stack} -> :erlang.raise(kind, reason, stack)
        end

      {:DOWN, ^mon, _, ^pid, reason} ->
        exit(reason)
    end
  end

  defp compile_once(path, key, digest, bytes) do
    # `mix test` switches debug info off; extraction needs it.
    previous = Code.get_compiler_option(:debug_info)
    conflict = Code.get_compiler_option(:ignore_module_conflict)
    Code.put_compiler_option(:debug_info, true)
    # an edited fixture legitimately redefines its modules
    Code.put_compiler_option(:ignore_module_conflict, true)

    mods =
      try do
        Code.compile_string(bytes, path)
      after
        Code.put_compiler_option(:debug_info, previous)
        Code.put_compiler_option(:ignore_module_conflict, conflict)
      end

    for {mod, bin} <- mods, do: :persistent_term.put({__MODULE__, :beam, mod}, bin)

    # A macro can read a resource at expansion time, even when the
    # provider's own BEAM is unchanged. Neither a hash of the source
    # nor a hash taken after compilation identifies what it read.
    if is_nil(digest) or Enum.any?(mods, &external_resource?/1) do
      :persistent_term.erase(key)
      {mods, nil}
    else
      :persistent_term.put(key, {digest, mods})
      {mods, digest}
    end
  end

  defp external_resource?({mod, bin}) do
    {:ok, {^mod, [attributes: attrs]}} = :beam_lib.chunks(bin, [:attributes])
    Keyword.has_key?(attrs, :external_resource)
  end

  @doc """
  The BEAM binary of a module: from one of `dirs` if it is there (so a
  patched build can be checked next to the original without loading it),
  else as compiled by `compile_file/1`, else from the code path.
  """
  @spec beam(module(), [Path.t()]) :: {:ok, binary()} | :error
  def beam(module, dirs \\ []) do
    file = Enum.find(Enum.map(dirs, &Path.join(&1, "#{module}.beam")), &File.exists?/1)

    cond do
      file ->
        {:ok, File.read!(file)}

      bin = :persistent_term.get({__MODULE__, :beam, module}, nil) ->
        {:ok, bin}

      true ->
        case :code.get_object_code(module) do
          {^module, bin, _file} -> {:ok, bin}
          :error -> :error
        end
    end
  end

  @doc """
  The functions a module exports, by the BEAM file that `beam/2` gives, or
  nil when there is none. (Of a module of the library this is the real one,
  also where the model has code of its own in its place.)
  """
  @spec exports(module(), [Path.t()]) :: MapSet.t({atom(), arity()}) | nil
  def exports(module, dirs \\ []) do
    with {:ok, bin} <- beam(module, dirs),
         {:ok, {^module, [exports: exports]}} <- :beam_lib.chunks(bin, [:exports]) do
      MapSet.new(exports)
    else
      # (erlang, which the VM has without a file on the code path)
      _ ->
        if Code.ensure_loaded?(module), do: MapSet.new(module.module_info(:exports))
    end
  end

  @doc """
  Whether the scenario has code of its own for a module that is installed:
  in a directory of `ebin:` or compiled from `files:`. The same code as the
  installed one (by its MD5, which leaves out debug information) is none.
  """
  @spec replaced?(module(), [Path.t()]) :: boolean()
  def replaced?(module, dirs \\ []) do
    with {^module, installed, _file} <- :code.get_object_code(module),
         {:ok, bin} when bin != installed <- beam(module, dirs) do
      :beam_lib.md5(bin) != :beam_lib.md5(installed)
    else
      _ -> false
    end
  end

  @doc "SHA-256 of the BEAM binary that `core/2` reads, or \"unknown\"."
  @spec beam_digest(module(), [Path.t()]) :: String.t()
  def beam_digest(module, dirs \\ []) do
    case beam(module, dirs) do
      {:ok, bin} -> :crypto.hash(:sha256, bin) |> Base.encode16(case: :lower)
      :error -> "unknown"
    end
  end

  @doc "Core Erlang (`:cerl` records) of a module, or `:error`."
  @spec core(module(), [Path.t()]) :: {:ok, :cerl.cerl()} | :error
  def core(module, dirs \\ []) do
    with {:ok, bin} <- beam(module, dirs),
         {:ok, {^module, [debug_info: {:debug_info_v1, backend, data}]}} <-
           :beam_lib.chunks(bin, [:debug_info]),
         {:ok, core} <- backend.debug_info(:core_v1, module, data, []) do
      {:ok, core}
    else
      _ -> :error
    end
  end

  # Elixir leaves unused defp functions out of Core Erlang. Their names
  # still distinguish a private target from missing scenario code.
  @doc false
  def unused_private(module, dirs) do
    with {:ok, bin} <- beam(module, dirs),
         {:ok, {^module, [debug_info: {:debug_info_v1, :elixir_erl, data}]}} <-
           :beam_lib.chunks(bin, [:debug_info]),
         {:ok, %{definitions: defs, unreachable: unused}} <-
           :elixir_erl.debug_info(:elixir_v1, module, data, []) do
      for {fa, :defp, _, _} <- defs, fa in unused, do: fa
    else
      _ -> []
    end
  end

  @doc "Source file recorded in the module's compile info."
  @spec source(module()) :: String.t()
  def source(module) do
    case absolute_source(module) do
      nil -> to_string(module)
      source -> Path.relative_to_cwd(source)
    end
  end

  defp absolute_source(module) do
    with {:ok, bin} <- beam(module),
         {:ok, {^module, [compile_info: info]}} <- :beam_lib.chunks(bin, [:compile_info]),
         source when source != nil <- info[:source] do
      to_string(source)
    else
      _ -> nil
    end
  end

  @doc """
  The file a location in `module` is shown with. The compiler records
  `file` as it was written when the module was compiled, which is
  relative to that application's directory: in an umbrella, or for a
  dependency, `lib/worker.ex` is then not the file of that name in the
  directory the check runs from. Where the module's own source is known
  and is inside this project (below the current directory, or below a
  directory up to three levels up that has a `mix.exs`), the path from
  here to it is given instead.
  """
  @spec shown_file(module() | nil, String.t()) :: String.t()
  def shown_file(nil, file), do: Path.relative_to_cwd(file)

  def shown_file(module, file) do
    key = {__MODULE__, :shown, module, file, File.cwd!()}

    case :persistent_term.get(key, nil) do
      nil ->
        shown = resolve(absolute_source(module), file)
        :persistent_term.put(key, shown)
        shown

      shown ->
        shown
    end
  end

  defp resolve(nil, file), do: Path.relative_to_cwd(file)

  defp resolve(source, file) do
    cwd = File.cwd!()
    under? = fn dir -> source == dir or String.starts_with?(source, dir <> "/") end

    root =
      Enum.find([cwd | Enum.take(ancestors(cwd), 3)], fn dir ->
        under?.(dir) and (dir == cwd or File.exists?(Path.join(dir, "mix.exs")))
      end)

    cond do
      # (a file included by the module, a macro of another file)
      not (source == file or String.ends_with?(source, "/" <> file)) -> Path.relative_to_cwd(file)
      root == nil or Path.expand(file) == source -> Path.relative_to_cwd(file)
      true -> Path.relative_to(source, cwd, force: true)
    end
  end

  defp ancestors("/"), do: []
  defp ancestors(dir), do: [Path.dirname(dir) | ancestors(Path.dirname(dir))]

  @doc "Pretty-printed Core Erlang, for inspection."
  @spec core_text(module()) :: String.t()
  def core_text(module) do
    {:ok, core} = core(module)
    core |> :core_pp.format() |> IO.iodata_to_binary()
  end
end
