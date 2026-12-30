-module(gla_named_fun).
-compile([export_all, nowarn_export_all]).

%% `fun G(N) -> ... G(N - 1) ... end`: the name is that of the fun, also where
%% the module has a function with the same one.

'G'(_) -> module_function.
'G'(_, _) -> module_function2.
'H'(X) -> {h, X}.
simple() -> F = fun G(0) -> named_fun; G(N) -> G(N-1) end, F(2).
captured() -> X = make(7), F = fun G(0) -> X; G(N) -> G(N-1) end, F(2).
outside() -> F = fun G(0) -> named_fun; G(N) -> G(N-1) end, {F(1), 'G'(1)}.
passed() -> lists:map(fun G(0) -> zero; G(N) -> {N, G(N-1)} end, [0, 1, 2]).
itself() -> F = fun G(0) -> G; G(N) -> G(N-1) end, {is_function(F(1), 1), F(1) =:= F, (F(1))(0) =:= F}.
arity2() -> F = fun G(0, A) -> A; G(N, A) -> G(N-1, [N|A]) end, F(3, []).
nested() -> F = fun G(0) -> []; G(N) -> I = fun H(0) -> N; H(M) -> H(M-1) end, [I(2) | G(N-1)] end, F(3).
shadow() -> F = fun G(0) -> 0; G(N) -> (fun G(0) -> inner; G(M) -> G(M-1) end)(N) end, F(2).
no_such() -> F = fun Zed(0) -> zed; Zed(N) -> Zed(N-1) end, F(3).
handed() -> F = fun G([]) -> []; G([H|T]) when is_list(H) -> [G(H)|G(T)]; G([H|T]) -> [H+1|G(T)] end, F([1,[2,3],[]]).
effects() -> Me = self(), F = fun G(0) -> ok; G(N) -> Me ! {n, N}, G(N-1) end, F(2), [receive {n, A} -> A end || _ <- [1,2]].
in_spawn() -> Me = self(), spawn(fun G() -> Me ! {self(), is_function(G, 0)} end), receive {_, B} -> B end.
as_arg() -> F = fun G(0) -> []; G(N) -> lists:flatmap(G, [N-1]) ++ [N] end, F(3).
looked() -> F = fun G([]) -> []; G([N|T]) -> [whereis(N) =:= undefined | G(T)] end, F([nope, nope2]).
make(X) -> X.
all() -> [simple, captured, outside, passed, itself, arity2, nested, shadow, no_such, handed, effects, in_spawn, as_arg, looked].
