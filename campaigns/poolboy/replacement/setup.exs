source = System.get_env("POOLBOY_SRC", "_gla/poolboy-main")
ebin = Path.expand("_gla/poolboy-replacement/otp-#{System.otp_release()}/ebin")
File.mkdir_p!(ebin)

for {mod, expected} <- [
      poolboy: "f3593d64198ed541a4f3181a1fddc018f1bc08529cc336f4f4318777297e08a3",
      poolboy_sup: "40e411b3d2591885e200a4ea89960e405fabf52e79a7076191c1cd12d2287f8b"
    ] do
  path = Path.join(source, "src/#{mod}.erl")
  ^expected = Base.encode16(:crypto.hash(:sha256, File.read!(path)), case: :lower)
  {:ok, ^mod} = :compile.file(to_charlist(path), [:debug_info, {:outdir, to_charlist(ebin)}])
end

Code.prepend_path(ebin)
file = Path.join(__DIR__, "client.ex")
Code.require_file(file)
args = [worker_module: Replacement.Worker, size: 1, max_overflow: 1]
{file, ebin, args}
