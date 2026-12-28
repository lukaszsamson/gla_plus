defmodule GlaPlus.ReplayOTP do
  @moduledoc false

  # Only the renamed copies built by GlaReplay.Instrument for OTP
  # protocols. The scenario modules are always compiled from scratch.
  @copies [
    {:global, :gla_global},
    {:gen_server, :gla_lock},
    {:gen_server, :gla_multi},
    {:gen_server, :gla_abcast},
    {:rpc, :gla_rpc},
    {:erpc, :gla_erpc},
    {:supervisor, :gla_supervisor}
  ]

  def compile(dir, mod, copy, beam, gates, forms, options) when {mod, copy} in @copies do
    case compiler() do
      nil -> :compile.noenv_forms(forms, options)
      compiler -> cached(dir, compiler, mod, copy, beam, gates, forms, options)
    end
  end

  def compile(_, _, _, _, _, forms, options), do: :compile.noenv_forms(forms, options)

  # A replay can start with a different compiler on its path. Include
  # all passes, even if a replacement kept the release number.
  defp compiler do
    dir = Path.join(:code.lib_dir(:compiler), "ebin")

    files =
      for path <- Path.wildcard(Path.join(dir, "*.beam")), do: {path, digest(File.read!(path))}

    if files != [], do: {:erlang.system_info(:version), :compile.module_info(:md5), files}
  rescue
    File.Error -> nil
  end

  defp cached(dir, compiler, mod, copy, beam, gates, forms, options) do
    # The order of a large map's entries can differ between fresh VMs.
    input =
      :erlang.term_to_binary({compiler, mod, copy, beam, gates, forms, options}, [:deterministic])

    path = Path.join(dir, Base.encode16(digest(input)))
    size = byte_size(input)

    # Check the whole input, and tolerate a writer still in progress.
    with {:ok, <<^input::binary-size(^size), checksum::binary-size(32), code::binary>>} <-
           File.read(path),
         ^checksum <- digest(code) do
      {:ok, copy, code}
    else
      _ ->
        case :compile.noenv_forms(forms, options) do
          {:ok, ^copy, code} = result ->
            File.write(path, [input, digest(code), code], [:exclusive])
            result

          other ->
            other
        end
    end
  end

  defp digest(data), do: :crypto.hash(:sha256, data)
end
