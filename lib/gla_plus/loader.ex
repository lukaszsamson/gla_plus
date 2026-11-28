defmodule GlaPlus.Loader do
  @moduledoc """
  Compiles fixture files and extracts Core Erlang from BEAM debug info,
  the same way Lynx does.
  """

  @doc """
  Compiles a source file once per VM and returns `[{module, beam_binary}]`.
  Modules compiled in memory have no `.beam` on disk, so the binaries are
  kept for later extraction.
  """
  @spec compile_file(Path.t()) :: [{module(), binary()}]
  def compile_file(path) do
    # Keyed by content, so an edited file is recompiled instead of an old
    # BEAM being checked against a new source.
    key = {__MODULE__, Path.expand(path), :crypto.hash(:sha256, File.read!(path))}

    case :persistent_term.get(key, nil) do
      nil ->
        # `mix test` switches debug info off; extraction needs it.
        previous = Code.get_compiler_option(:debug_info)
        conflict = Code.get_compiler_option(:ignore_module_conflict)
        Code.put_compiler_option(:debug_info, true)
        # an edited fixture legitimately redefines its modules
        Code.put_compiler_option(:ignore_module_conflict, true)

        mods =
          try do
            Code.compile_file(path)
          after
            Code.put_compiler_option(:debug_info, previous)
            Code.put_compiler_option(:ignore_module_conflict, conflict)
          end

        :persistent_term.put(key, mods)
        for {mod, bin} <- mods, do: :persistent_term.put({__MODULE__, :beam, mod}, bin)
        mods

      mods ->
        # The file may have been changed and changed back in between: make
        # this version the current one again, both for extraction and in
        # the VM.
        for {mod, bin} <- mods do
          if :persistent_term.get({__MODULE__, :beam, mod}, nil) != bin do
            :persistent_term.put({__MODULE__, :beam, mod}, bin)
            :code.load_binary(mod, to_charlist(path), bin)
          end
        end

        mods
    end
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

  @doc "Source file recorded in the module's compile info."
  @spec source(module()) :: String.t()
  def source(module) do
    with {:ok, bin} <- beam(module),
         {:ok, {^module, [compile_info: info]}} <- :beam_lib.chunks(bin, [:compile_info]),
         source when source != nil <- info[:source] do
      Path.relative_to_cwd(to_string(source))
    else
      _ -> to_string(module)
    end
  end

  @doc "Pretty-printed Core Erlang, for inspection."
  @spec core_text(module()) :: String.t()
  def core_text(module) do
    {:ok, core} = core(module)
    core |> :core_pp.format() |> IO.iodata_to_binary()
  end
end
