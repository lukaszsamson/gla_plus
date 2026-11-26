%% Erlang comprehensions with effects: local loops (letrec) in Core Erlang.
-module(gla_lc).
-export([tell_all/2, ask_all/1, notes/2]).

tell_all(Peer, Items) ->
    _ = [Peer ! {note, X} || X <- Items, X =/= skip],
    told.

ask_all(Servers) ->
    [gen_server:call(S, n) || S <- Servers].

notes(0, Acc) -> lists:reverse(Acc);
notes(N, Acc) ->
    receive {note, X} -> notes(N - 1, [X | Acc]) end.
