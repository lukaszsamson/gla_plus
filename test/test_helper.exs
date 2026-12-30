# `mix test` alone runs the fast tier. What it leaves out, by tag:
#   :full      heavier tests of GLA+, before a release: mix test --include full,
#              or all of them at the same time with scripts/matrix.sh
#   :slow      large state spaces, minutes to hours: scripts/slow.sh
#   :upstream  checks of other projects' code: scripts/upstream.sh
#
# scripts/partitions.sh names the tier in GLA_TIER, because it leaves out
# :timing as well, and `--include` would win over that. GLA_TIMES=PATH
# records the time of every test there (test/support/times_formatter.ex).
exclude =
  case System.get_env("GLA_TIER", "fast") do
    "fast" -> [:slow, :upstream, :full]
    "full" -> [:slow, :upstream]
    "upstream" -> []
    "upstream-default" -> [:slow]
  end

# Parallel partitions can each be booting two or three fresh nodes.
# Limit only the VMs they start. ERL_AFLAGS comes before both the
# caller's flags and a replay node's own +S on the command line.
if System.get_env("GLA_TIER") in ["fast", "full"] and
     System.get_env("MIX_TEST_PARTITION") not in [nil, "timing"] do
  System.put_env("ERL_AFLAGS", "+S 2:2 +sbwt none " <> System.get_env("ERL_AFLAGS", ""))
end

times = if System.get_env("GLA_TIMES"), do: [GlaPlus.TimesFormatter], else: []

# (assert_receive waits for what is to come: 100 ms, the default, is less
# than a busy machine can stand still. The time of a test, 60 s by default,
# is there to end one that hangs, not one that is slow)
ExUnit.start(
  exclude: exclude,
  assert_receive_timeout: 10_000,
  timeout: 600_000,
  formatters: [ExUnit.CLIFormatter | times]
)
