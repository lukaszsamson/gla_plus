import TLX

# What a counter is, written with TLX: it starts at 0 and only ever
# goes up by one, up to `max`. test/step65_laws_test.exs checks that the
# model of Fix.Laws.Counter with its clients refines it.
defspec GlaPlus.Test.AbstractCounter do
  variable(:cnt, 0)
  constant(:max)

  action :inc do
    guard(e(cnt < max))
    next(:cnt, e(cnt + 1))
  end

  invariant(:bounded, e(cnt >= 0 and cnt <= max))
end
