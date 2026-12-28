# Dynamic class-data sharing for scripts/partitions.sh. Use System.cmd so
# HotSpot gets to write its archive on exit, after TLC prints its result.
alias GlaPlus.TLC

out = System.fetch_env!("OUT") |> Path.expand()
dir = Path.join(out, "training")
File.mkdir_p!(dir)

for file <- ~w(priv/tla/GlaTerm.tla test/tla/GlaTermTest.tla test/tla/GlaTermTest.cfg) do
  File.cp!(file, Path.join(dir, Path.basename(file)))
end

args = [
  "-Djava.io.tmpdir=#{dir}",
  "-XX:+UseParallelGC",
  "-XX:ParallelGCThreads=2",
  "-XX:TieredStopAtLevel=1",
  "-XX:ArchiveClassesAtExit=#{out}/tlc.jsa",
  "-cp",
  TLC.jar!(),
  "tlc2.TLC",
  "-workers",
  "1",
  "-fp",
  "0",
  "GlaTermTest.tla"
]

{log, status} = System.cmd(TLC.java!(), args, cd: dir, stderr_to_stdout: true)
IO.write(log)
System.halt(status)
