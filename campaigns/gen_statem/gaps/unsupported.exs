# mix run --no-compile campaigns/gen_statem/gaps/unsupported.exs [FUNCTION ...]
#
# Every function of unsupported.ex in the model and on the BEAM.
Code.compile_file(Path.join(__DIR__, "../compare.ex"))
file = Path.join(__DIR__, "unsupported.ex")

all =
  ~w(reply_1 reply_1_one name_local start_timeout hibernate_after spawn_opt start_monitor enter_loop
     change_module push_module options_none options_abs bad_from unknown_action repeat_in_enter
     send_request receive_response_1 wait_response check_response collection reqids_add
     replace_state suspend sys_terminate call_itself)

chosen = if System.argv() == [], do: all, else: System.argv()

for name <- chosen,
    do:
      GS.Compare.gap(name, file, GS.U, String.to_atom(name),
        runs: if(name == "name_local", do: 1, else: 20)
      )
