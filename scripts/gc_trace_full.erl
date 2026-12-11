-module(gc_trace_full).
-export([run/2]).

%% Trace GC events on all processes for Ms milliseconds and write EVERY GC
%% trace message to File, one Erlang term per line:
%%   {Event, Pid, Kind, RegisteredName, InitialCall, Timestamp, Info, [{parent, Parent}]}.
%% Kind is conn | stream | other | dead, classified like gc_trace.erl from
%% '$initial_call' ({cowboy_clear,_,_} / {cowboy_stream_h,_,_}); processes that
%% exited before they could be sampled are classified from the MFA of their
%% spawn trace (proc tracing), which also gives the parent pid.
%% Trace messages are written by the VM itself to a binary trace file
%% (trace port, {file, ...}), so no Erlang tracer process can fall behind.
%% The file is converted to text afterwards. Timestamp is monotonic
%% ({MegaSecs, Secs, MicroSecs}).
run(Ms, File) ->
	Raw = File ++ ".trace",
	Tab = ets:new(gc_kinds, [public, set]),
	sample(Tab),
	Sampler = spawn(fun() -> sample_loop(Tab) end),
	Self = self(),
	%% The trace port is owned by a keeper process that lives until conversion ends.
	Keeper = spawn(fun() ->
		Port = (dbg:trace_port(file, Raw))(),
		erlang:trace(processes, true, [garbage_collection, procs, timestamp, {tracer, Port}]),
		erlang:trace(Sampler, false, [garbage_collection, procs]),
		Self ! {ready, Port},
		receive stop -> ok end,
		erlang:trace(processes, false, [garbage_collection, procs]),
		erlang:port_close(Port),
		Self ! stopped
	end),
	receive {ready, _} -> ok end,
	timer:sleep(Ms),
	Keeper ! stop,
	receive stopped -> ok end,
	Sampler ! {stop, Self},
	receive sampler_stopped -> ok end,
	sample(Tab),
	N = convert(Raw, File, Tab),
	file:delete(Raw),
	ets:delete(Tab),
	N.

read_trace(Raw, Fun, Acc0) ->
	Self = self(),
	Pid = dbg:trace_client(file, Raw, {fun(M, A) ->
			case M of
				end_of_trace -> Self ! {eot, self()}, A;
				_ -> Fun(M, A)
			end
		end, Acc0}),
	receive {eot, Pid} -> ok end.

convert(Raw, File, Tab) ->
	Spawned = ets:new(gc_spawned, [public, set]),
	%% Pass 1: record spawns (child -> parent, initial call).
	read_trace(Raw, fun collect_spawn/2, Spawned),
	{ok, Fd} = file:open(File, [write]),
	read_trace(Raw, fun(M, N) -> write_event(M, N, Fd, Tab, Spawned) end, 0),
	ok = file:close(Fd),
	N = ets:info(Spawned, size),
	_ = N,
	ets:delete(Spawned),
	count_lines(File).

collect_spawn({trace_ts, P, spawn, C, MFA, _Ts}, S) -> ets:insert(S, {C, P, mfa_ic(MFA)}), S;
collect_spawn({trace, P, spawn, C, MFA}, S) -> ets:insert(S, {C, P, mfa_ic(MFA)}), S;
collect_spawn(_M, S) -> S.

write_event(end_of_trace, N, _Fd, _Tab, _Spawned) -> N;
write_event(M, N, Fd, Tab, Spawned) ->
	{Pid, Ts, Tag, Info} = split(M),
	case is_gc_event(Tag) of
		false -> N;
		true ->
			{Kind0, Reg, IC0} = case Pid =/= undefined andalso ets:lookup(Tab, Pid) of
				[{_, K, R, I}] -> {K, R, I};
				_ -> {dead, undefined, undefined}
			end,
			Sp = case Pid =/= undefined andalso ets:lookup(Spawned, Pid) of
				[{_, Par, SIC}] -> {Par, SIC};
				_ -> undefined
			end,
			{Kind, IC, ParentInfo} = classify(Kind0, IC0, Sp, Tab),
			ok = file:write(Fd, [io_lib:format("~0p.~n",
				[{Tag, Pid, Kind, Reg, IC, Ts, Info, [{parent, ParentInfo}]}])]),
			N + 1
	end.

count_lines(File) ->
	{ok, B} = file:read_file(File),
	length(binary:matches(B, <<"\n">>)).

classify(Kind0, IC0, undefined, _Tab) -> {Kind0, IC0, undefined};
classify(Kind0, IC0, {Par, SIC}, Tab) ->
	{Kind, IC} = case Kind0 of
		dead -> {kind_of_ic(SIC), SIC};
		_ -> {Kind0, IC0}
	end,
	PK = case ets:lookup(Tab, Par) of [{_, K2, _, _}] -> {Par, K2}; _ -> {Par, unknown} end,
	{Kind, IC, PK}.

is_gc_event(Tag) -> is_atom(Tag) andalso lists:prefix("gc_", atom_to_list(Tag)).

kind_of_ic(SIC) ->
	case SIC of
		{cowboy_clear, _, _} -> conn;
		{cowboy_stream_h, _, _} -> stream;
		_ -> other
	end.

%% proc_lib spawns show {proc_lib, init_p, [Parent, Ancestors, M, F, A]}.
mfa_ic({proc_lib, init_p, [_, _, M, F, A]}) when is_list(A) -> {M, F, length(A)};
mfa_ic({proc_lib, init_p, [_, _, M, F, A]}) when is_integer(A) -> {M, F, A};
mfa_ic({M, F, A}) when is_list(A) -> {M, F, length(A)};
mfa_ic({M, F, A}) -> {M, F, A};
mfa_ic(_) -> undefined.

sample_loop(Tab) ->
	sample(Tab),
	receive {stop, From} -> From ! sampler_stopped after 20 -> sample_loop(Tab) end.

sample(Tab) ->
	lists:foreach(fun(P) ->
		case ets:member(Tab, P) of
			true -> ok;
			false ->
				Reg = case erlang:process_info(P, registered_name) of
					{registered_name, R} -> R;
					_ -> undefined
				end,
				case erlang:process_info(P, dictionary) of
					{dictionary, D} ->
						IC = proplists:get_value('$initial_call', D),
						Kind = case IC of
							{cowboy_clear, _, _} -> conn;
							{cowboy_stream_h, _, _} -> stream;
							_ -> other
						end,
						ets:insert(Tab, {P, Kind, Reg, IC});
					_ -> ok
				end
		end
	end, erlang:processes()).

split({trace_ts, P, Tag, Info, Ts}) -> {P, Ts, Tag, Info};
split({trace, P, Tag, Info}) -> {P, undefined, Tag, Info};
split({trace_ts, P, Tag, Info, Extra, Ts}) -> {P, Ts, Tag, {Info, Extra}};
split({trace, P, Tag, Info, Extra}) -> {P, undefined, Tag, {Info, Extra}};
split(Other) -> {undefined, undefined, other_message, Other}.
