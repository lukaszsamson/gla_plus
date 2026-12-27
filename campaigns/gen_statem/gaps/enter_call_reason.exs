# mix run --no-compile campaigns/gen_statem/gaps/enter_call_reason.exs
#
# The model lacks the run of the BEAM, and has another: the two reasons are
# the wrong way round. (:postpone and an event type that is one have the same
# reason in both: bad_state_enter_action_from_state_function.)
Code.compile_file(Path.join(__DIR__, "../compare.ex"))
file = Path.join(__DIR__, "enter_call_reason.ex")
GS.Compare.gap("postpone_true", file, GS.EnterReason, :postpone)
GS.Compare.gap("next_event_of_a_bad_type", file, GS.EnterReason, :next_event)
