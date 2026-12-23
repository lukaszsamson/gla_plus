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

times = if System.get_env("GLA_TIMES"), do: [GlaPlus.TimesFormatter], else: []
ExUnit.start(exclude: exclude, formatters: [ExUnit.CLIFormatter | times])
