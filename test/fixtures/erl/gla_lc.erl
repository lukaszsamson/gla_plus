%% Erlang comprehensions with effects: local loops (letrec) in Core Erlang.
-module(gla_lc).
-export([tell_all/2, ask_all/1, notes/2, via_apply/3, double/1, call_fun/2, old_catch/1]).

tell_all(Peer, Items) ->
    _ = [Peer ! {note, X} || X <- Items, X =/= skip],
    told.

ask_all(Servers) ->
    [gen_server:call(S, n) || S <- Servers].

notes(0, Acc) -> lists:reverse(Acc);
notes(N, Acc) ->
    receive {note, X} -> notes(N - 1, [X | Acc]) end.

%% apply/3 and apply/2 as Erlang writes them
via_apply(M, F, X) -> erlang:apply(M, F, [X]).
double(X) -> X * 2.
call_fun(F, X) -> erlang:apply(F, [X]).

%% catch Expr
old_catch(thrown) -> catch throw(value);
old_catch(exited) -> catch exit(reason);
old_catch(failed) -> catch erlang:error(bad);
old_catch(fine) -> catch fine;
old_catch({send, P}) -> catch (P ! {note, 1}), catch gen_server:call(nobody_here, x).
