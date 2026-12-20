# What `mix dialyzer` is not asked about, and why.
[
  # MapSet is opaque to Dialyzer, and Elixir's own MapSet functions are
  # reported for looking inside it wherever a set is kept in a tuple, a
  # map or the process dictionary. Nothing here looks inside a MapSet.
  {"lib/gla_plus/compiler.ex", :call_with_opaque},
  {"lib/gla_plus/compiler.ex", :call_without_opaque},
  {"lib/gla_plus/census.ex", :call_with_opaque},
  {"lib/gla_plus/census.ex", :call_without_opaque},
  {"lib/gla_plus/survey.ex", :call_with_opaque},
  {"lib/gla_plus/survey.ex", :call_without_opaque},
  # unsup/2 in a guard throws to the guard's compiler: it does not return
  {"lib/gla_plus/compiler.ex", :call},
  # @task_announces is a constant of the Elixir the library is compiled
  # with: one branch of the `if` is dead in every build, by design
  {"lib/gla_plus/models/task_stream.ex", :pattern_match},
  # [:alias | ref] is the tag gen.erl gives a request: an improper list
  # on purpose
  {"lib/gla_plus/prelude.ex", :improper_list_constr},
  # the worker of an :erpc request ends with exit/1 as OTP's does
  # (erpc:execute_call/4): a function that never returns, on purpose
  {"lib/gla_plus/prelude.ex", :no_return}
]
