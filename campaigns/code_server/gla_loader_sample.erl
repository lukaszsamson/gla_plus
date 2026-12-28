-module(gla_loader_sample).
-on_load(init/0).
-export([ready/0]).

init() ->
    gla_loader_control ! {on_load, self()},
    receive
        {finish, Result} -> Result
    after 10000 -> timeout
    end.

ready() -> true.
