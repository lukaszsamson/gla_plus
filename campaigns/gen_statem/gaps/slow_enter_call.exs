# mix run --no-compile campaigns/gen_statem/gaps/slow_enter_call.exs
#
# The model lacks a run of the BEAM. With a clock, and where the code does not
# have the atom update (GlaSmUpdates), the timeouts of the callback start
# before the state enter call: here the timeout is due at 50 ms, and comes
# before a message sent at 125 ms. A law that says so passes.
Code.compile_file(Path.join(__DIR__, "../compare.ex"))
file = Path.join(__DIR__, "slow_enter_call.ex")
GS.Compare.gap("slow_enter_call", file, GS.SlowEnter, :run)
