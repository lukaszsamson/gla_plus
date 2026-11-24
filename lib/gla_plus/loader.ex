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
  def compile_file(path) do
    key = {__MODULE__, Path.expand(path)}

    case :persistent_term.get(key, nil) do
      nil ->
        # `mix test` switches debug info off; extraction needs it.
        previous = Code.get_compiler_option(:debug_info)
        Code.put_compiler_option(:debug_info, true)

        mods =
          try do
            Code.compile_file(path)
          after
            Code.put_compiler_option(:debug_info, previous)
          end

        :persistent_term.put(key, mods)
        for {mod, bin} <- mods, do: :persistent_term.put({__MODULE__, :beam, mod}, bin)
        mods

      mods ->
        mods
    end
  end

  @doc "The BEAM binary of a module compiled by `compile_file/1` or found on disk."
  def beam(module) do
    case :persistent_term.get({__MODULE__, :beam, module}, nil) do
      nil ->
        case :code.get_object_code(module) do
          {^module, bin, _file} -> {:ok, bin}
          :error -> :error
        end

      bin ->
        {:ok, bin}
    end
  end

  @doc "Core Erlang (`:cerl` records) of a module, or `:error`."
  def core(module) do
    with {:ok, bin} <- beam(module),
         {:ok, {^module, [debug_info: {:debug_info_v1, backend, data}]}} <-
           :beam_lib.chunks(bin, [:debug_info]),
         {:ok, core} <- backend.debug_info(:core_v1, module, data, []) do
      {:ok, core}
    else
      _ -> :error
    end
  end

  @doc "Source file recorded in the module's compile info."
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
  def core_text(module) do
    {:ok, core} = core(module)
    core |> :core_pp.format() |> IO.iodata_to_binary()
  end
end
