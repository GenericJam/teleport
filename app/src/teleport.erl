%% teleport.erl — BEAM bootstrap for Teleport.
%% Called by the iOS/Android native launcher via -eval 'teleport:start().'.
%% Starts the OTP ecosystem in order, then hands off to the Elixir app module.
-module(teleport).
-export([start/0, step/3]).

start() ->
    Log = fun mob_nif:log/1,
    step(1, fun() -> application:start(compiler) end, Log),
    step(2, fun() -> application:start(elixir)   end, Log),
    step(3, fun() -> application:start(logger)   end, Log),
    step(4, fun() -> mob_nif:platform()          end, Log),
    step(5, fun() -> 'Elixir.Teleport.App':start() end, Log),
    timer:sleep(infinity).

%% Logs each step and its result. A step that raises is logged with its
%% stack and then re-raised: the launcher's eval fails and the app stops,
%% instead of sleeping forever with no root screen.
step(N, Fun, Log) ->
    Log("step " ++ integer_to_list(N) ++ " starting"),
    try Fun() of
        Result ->
            Log("step " ++ integer_to_list(N) ++ " => " ++
                lists:flatten(io_lib:format("~p", [Result]))),
            Result
    catch
        Class:Reason:Stack ->
            Log("step " ++ integer_to_list(N) ++ " failed: " ++
                lists:flatten(io_lib:format("~p:~p~n~p", [Class, Reason, Stack]))),
            erlang:raise(Class, Reason, Stack)
    end.
