# mix run --no-compile campaigns/gen_statem/gaps/odd_call.exs
#
# The model lacks the run of the BEAM, and has another: gen_statem makes an
# event of the type {:call, From} of it, whatever From is; the model an :info.
# (With a GenServer the check stops as unsupported.)
Code.compile_file(Path.join(__DIR__, "../compare.ex"))
GS.Compare.gap("odd_call", Path.join(__DIR__, "odd_call.ex"), GS.OddCall, :run)
