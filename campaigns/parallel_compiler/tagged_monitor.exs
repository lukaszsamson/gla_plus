%{
  name: "compiler_tagged_monitor",
  files: ["tagged_monitor.ex"],
  clients: [c1: {Campaign.TaggedMonitor, :run, []}],
  finally: [{Campaign.TaggedMonitor, :loaded}],
  checks: [:no_stray_messages, :no_leftover_processes]
}
