# mix run --no-compile campaigns/gen_statem/gaps/source.exs [SECONDS]
#
# Can gen_statem.erl be checked from its own source, as supervisor.erl is? The
# installed file, with the module renamed (the calls to :gen_statem are the
# kernel's), and the smallest program. No: see the README. SECONDS is the
# limit for the translation (default 60).
seconds = String.to_integer(List.first(System.argv()) || "60")
stdlib = to_string(:code.lib_dir(:stdlib))
out = Path.expand("_gla/gen_statem/source")
File.mkdir_p!(out)

source =
  Path.join(stdlib, "src/gen_statem.erl")
  |> File.read!()
  |> String.replace("-module(gen_statem)", "-module(gs_src)")

File.write!(Path.join(out, "gs_src.erl"), source)

{:ok, :gs_src} =
  :compile.file(String.to_charlist(Path.join(out, "gs_src")), [
    :debug_info,
    outdir: String.to_charlist(out),
    i: String.to_charlist(Path.join(stdlib, "src")),
    i: String.to_charlist(Path.join(to_string(:code.lib_dir(:kernel)), "include"))
  ])

Code.prepend_path(out)

for function <- [:start_link, :init_it, :loop] do
  result =
    GlaPlus.Check.run(%{
      name: "gs_source_#{function}",
      files: [Path.join(__DIR__, "source.ex")],
      modules: [:gs_src],
      ebin: [out],
      clients: [c1: {GS.Source, function, []}],
      clock: :quiet,
      observe: {GS.Source, :ends},
      timeout: 60,
      translate_timeout: seconds,
      bounds: %{max_mailbox: 8, max_int: 2000, max_spawns: 4}
    })

  IO.puts(
    "#{function}: BEAM #{inspect(apply(GS.Source, function, []))}, model #{result.kind} #{result.reason || inspect(result.terminals)}"
  )
end
