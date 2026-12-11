-module(perf_srv).
-export([start/0, init/2]).

start() ->
	{ok, _} = application:ensure_all_started(cowboy),
	Big = binary:copy(<<"0123456789abcdef">>, 4096), %% 64 KiB
	persistent_term:put(big, Big),
	Dispatch = cowboy_router:compile([{'_', [
		{"/hello", ?MODULE, hello},
		{"/big", ?MODULE, big},
		{"/post", ?MODULE, post},
		{"/stats", ?MODULE, stats},
		{"/gctrace", ?MODULE, gctrace},
		{"/icdump", ?MODULE, icdump},
		{"/gcfull/[...]", ?MODULE, gcfull}]}]),
	Opts = #{env => #{dispatch => Dispatch}, max_keepalive => infinity, request_timeout => infinity, idle_timeout => infinity,
		max_received_frame_rate => {100000000, 1}, max_reset_stream_rate => {100000000, 1}},
	{ok, _} = cowboy:start_clear(http, [{port, 8089}, {num_acceptors, 8}], Opts),
	io:format("listening~n").

init(Req0, hello) ->
	Req = cowboy_req:reply(200, #{<<"content-type">> => <<"text/plain">>}, <<"Hello world!">>, Req0),
	{ok, Req, hello};
init(Req0, big) ->
	Req = cowboy_req:reply(200, #{<<"content-type">> => <<"application/octet-stream">>},
		persistent_term:get(big), Req0),
	{ok, Req, big};
init(Req0, post) ->
	{ok, Body, Req1} = read_all(Req0, []),
	Req = cowboy_req:reply(200, #{<<"content-type">> => <<"text/plain">>},
		integer_to_binary(byte_size(Body)), Req1),
	{ok, Req, post};
init(Req0, icdump) ->
	{ok, cowboy_req:reply(200, #{}, io_lib:format("~0p~n", [ic:dump()]), Req0), icdump};
init(Req0, gcfull) ->
	[V, S] = cowboy_req:path_info(Req0),
	File = "/workspace/bench-otp-11966/gc-events/gc-events-" ++ binary_to_list(V) ++ "-" ++ binary_to_list(S) ++ ".txt",
	ok = filelib:ensure_dir(File),
	N = gc_trace_full:run(5000, File),
	{ok, cowboy_req:reply(200, #{}, io_lib:format("events=~b file=~s~n", [N, File]), Req0), gcfull};
init(Req0, gctrace) ->
	C = gc_trace:run(5000),
	{ok, cowboy_req:reply(200, #{}, io_lib:format("~0p~n", [lists:sort(maps:to_list(C))]), Req0), gctrace};
init(Req0, stats) ->
	{GCs, Words, _} = erlang:statistics(garbage_collection),
	M = erlang:memory(),
	Body = io_lib:format("gcs=~b words_reclaimed=~b total=~b processes=~b binary=~b~n",
		[GCs, Words, proplists:get_value(total, M), proplists:get_value(processes, M),
		 proplists:get_value(binary, M)]),
	{ok, cowboy_req:reply(200, #{}, Body, Req0), stats}.

read_all(Req0, Acc) ->
	case cowboy_req:read_body(Req0, #{length => 16#2000000}) of
		{ok, Data, Req} -> {ok, iolist_to_binary(lists:reverse([Data|Acc])), Req};
		{more, Data, Req} -> read_all(Req, [Data|Acc])
	end.
