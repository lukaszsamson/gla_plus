[src] = System.argv()
ebin = Path.expand("_gla/poolboy-waiters-ebin")
File.mkdir_p!(ebin)

for mod <- [:poolboy, :poolboy_sup] do
  {:ok, ^mod} =
    :compile.file(to_charlist(Path.join(src, "src/#{mod}.erl")), [
      :debug_info,
      {:outdir, to_charlist(ebin)}
    ])
end

Code.prepend_path(ebin)
Code.require_file("../client.ex", __DIR__)
