%% A comprehension with two generators: in Core Erlang a letrec in a letrec.
%% (Elixir's `for` with two generators becomes something else and is fine.)
-module(two_generators).
-export([run/1]).

run(Lists) ->
    [X || L <- Lists, X <- L].
