{base, _} = Code.eval_file(Path.join(__DIR__, "repeat.exs"))

%{base | name: "ex_unit_repeat_order", finally: [{Campaign.Repeat, :stable}]}
