# OTP 11966 GC traces (Cowboy under load)

Full `garbage_collection` trace events captured from a Cowboy server under load, on three OTP builds. Each capture covers a 5 s window that starts about 4 s into a 12 s load run. There is one file per OTP build and scenario (12 files), published as uncompressed `.txt` assets of the [v1 release](https://github.com/grok-99s/otp-11966-gc-traces/releases/tag/v1). The trace files are not stored in git.

Captured on 2026-12-11.

## OTP builds

All three builds use the JIT and the same configure flags:

```
--enable-jit --without-termcap --without-javac --without-wx --without-odbc --without-debugger --without-observer --without-et --without-megaco --without-diameter --without-jinterface
```

| Label | Build | Commit |
|---|---|---|
| `mbase` | base: erlang/otp master | `0c6cd9d17ef2a3d903f7f01861ee204105677d58` |
| `mpr` | base + PR [#11966](https://github.com/erlang/otp/pull/11966) (merged locally) | `cbd869649ed0d8739fcd49215c4b0f275e59ce76` |
| `mjv` | base + josevalim `jv-gc-old-vheap` commit `48ea3d4`, cherry-picked onto base | `be68a700b5beb346cbbac6ae60b429ec8698aa0b` |

Cowboy is master `bfcf7aa1c12c0b1d0dc3ed1d3bfde73124fcee97` (2.22.0), with its cowlib and ranch dependencies.

## Server

`scripts/perf_srv.erl` is a Cowboy clear-text listener on port 8089 with these routes:

| Route | Behaviour |
|---|---|
| `/hello` | replies `200` with the 12-byte body `Hello world!` |
| `/big` | replies `200` with a 64 KiB body |
| `/post` | reads the whole request body and replies with its size |
| `/gcfull/<variant>/<scenario>` | runs the 5 s full GC trace and writes the text file |

The server runs pinned with `taskset -c 0-3` and `+S 4:4`. The load generator runs pinned with `taskset -c 4-7`. The machine has 8 vCPUs (Intel Xeon, KVM).

## Scenarios and load commands

| Scenario | Load command (12 s) |
|---|---|
| `h1-hello` | `taskset -c 4-7 wrk -t4 -c50 -d12s http://127.0.0.1:8089/hello` |
| `h2-big64k` | `taskset -c 4-7 h2load -t4 -c16 -m10 -D 12 http://127.0.0.1:8089/big` (h2c) |
| `h1-post1m` | `taskset -c 4-7 wrk -t4 -c16 -d12s -s post1m.lua http://127.0.0.1:8089/post` (1 MiB POST body) |
| `h2-post1m` | `taskset -c 4-7 h2load -t4 -c16 -m4 -D 12 -d body1m.bin http://127.0.0.1:8089/post` (h2c, 1 MiB POST body) |

`body1m.bin` is 1 MiB of random bytes. `scripts/gcfull_run.sh` starts the server, starts the load, waits 4 s, then calls `/gcfull/...`, which traces for 5 s.

## How the traces were collected

`scripts/gc_trace_full.erl` does the capture:

- It enables `erlang:trace(processes, true, [garbage_collection, procs, timestamp, {tracer, Port}])`, where `Port` is the file trace port driver (`dbg:trace_port(file, ...)`). The VM writes the trace messages straight to a binary file.
- `procs` tracing is only used to recover the parent and the start MFA of processes that exit before they can be identified. Those `spawn`, `spawned`, `link`, `exit` and similar messages are **not** written to the text files.
- A sampler records the kind, registered name and `$initial_call` of live processes every 20 ms.
- After the window, the binary trace is converted to text. Only events whose tag starts with `gc_` are kept.

## Line format

Each line is one Erlang term ending with a dot:

```erlang
{Event, Pid, Kind, RegisteredName, InitialCall, Timestamp, Info, [{parent, Parent}]}.
```

Example:

```erlang
{gc_minor_start,<0.174.0>,conn,undefined,{cowboy_clear,connection_process,4},{1796,996231,441498},[{wordsize,10},{old_heap_block_size,4185},{heap_block_size,1598},{mbuf_size,10},{recent_size,62},{stack_size,25},{old_heap_size,1904},{heap_size,1570},{bin_vheap_size,17},{bin_vheap_block_size,46422},{bin_old_vheap_size,209},{bin_old_vheap_block_size,46422}],[{parent,undefined}]}.
```

| Field | Meaning |
|---|---|
| `Event` | `gc_minor_start`, `gc_minor_end`, `gc_major_start` or `gc_major_end` (`major` = fullsweep). In every file, the start and end counts match for both minor and major GCs. |
| `Pid` | the process that was garbage collected |
| `Kind` | see below |
| `RegisteredName` | registered name of the process, or `undefined` |
| `InitialCall` | `$initial_call` of the process, for example `{cowboy_clear,connection_process,4}` or `{cowboy_stream_h,request_process,3}`. For a process classified from its spawn trace, it is derived from the spawn MFA. `undefined` if unknown. |
| `Timestamp` | monotonic timestamp `{MegaSecs, Secs, MicroSecs}`. Events from different schedulers can be slightly out of order. |
| `Info` | the full info proplist of the trace message: `wordsize`, `old_heap_block_size`, `heap_block_size`, `mbuf_size`, `recent_size`, `stack_size`, `old_heap_size`, `heap_size`, `bin_vheap_size`, `bin_vheap_block_size`, `bin_old_vheap_size`, `bin_old_vheap_block_size` |
| `Parent` | `undefined`, or `{ParentPid, ParentKind}` from the spawn trace, for processes spawned while tracing was on |

### Kind

| Kind | Meaning |
|---|---|
| `conn` | Cowboy connection process (`$initial_call` = `{cowboy_clear, connection_process, 4}`) |
| `stream` | Cowboy stream/request process (`$initial_call` = `{cowboy_stream_h, request_process, 3}`) |
| `other` | any other process that was identified (system processes, the sampler, and so on) |
| `dead` | a process that could not be identified: it had already exited when sampled and had no spawn trace, for example because it was spawned before tracing started |

## Files

`req/s` is the throughput reported by the load generator over the whole 12 s load run, which includes the traced window. These captures are single runs made while tracing was on, so they are not benchmark figures.

| File | Bytes | Events (lines) | req/s during capture |
|---|---:|---:|---:|
| `gc-events-mbase-h1-post1m.txt` | 338,815,673 | 893,860 | 7,665 |
| `gc-events-mpr-h1-post1m.txt` | 306,757,846 | 807,230 | 7,041 |
| `gc-events-mjv-h1-post1m.txt` | 302,056,260 | 794,816 | 7,058 |
| `gc-events-mbase-h2-post1m.txt` | 301,210,545 | 789,686 | 4,441 |
| `gc-events-mpr-h2-post1m.txt` | 292,391,283 | 764,294 | 4,528 |
| `gc-events-mjv-h2-post1m.txt` | 302,771,423 | 791,886 | 4,678 |
| `gc-events-mbase-h1-hello.txt` | 714,405,089 | 1,889,274 | 86,711 |
| `gc-events-mpr-h1-hello.txt` | 767,019,764 | 2,028,276 | 84,975 |
| `gc-events-mjv-h1-hello.txt` | 903,694,318 | 2,390,672 | 83,659 |
| `gc-events-mbase-h2-big64k.txt` | 805,821,430 | 2,133,226 | 81,944 |
| `gc-events-mpr-h2-big64k.txt` | 725,201,107 | 1,919,802 | 73,632 |
| `gc-events-mjv-h2-big64k.txt` | 870,150,195 | 2,298,938 | 74,420 |

All captures use the full 5 s trace window.

## Scripts

| Script | Purpose |
|---|---|
| `scripts/gc_trace_full.erl` | GC tracing through the file trace port, plus conversion to text |
| `scripts/perf_srv.erl` | Cowboy server and the `/gcfull/...` endpoint |
| `scripts/gcfull_run.sh` | runs one capture: starts the server, starts the load, triggers the trace |
| `scripts/gcfull_mem.sh` | wraps `gcfull_run.sh` and samples peak RSS |
| `scripts/post1m.lua` | wrk script for the 1 MiB POST |
| `scripts/run.sh` | throughput benchmark runner (not used for these traces) |

The scripts contain the paths of the machine where the captures were made (`/workspace/bench-otp-11966`). Adjust them to reuse the scripts.

## Compressed copies

The same release also has gzip (`.txt.gz`) and zstd (`.txt.zst`) copies of each file. GitHub does not compress release assets in transit, so downloading a `.gz` or `.zst` copy transfers far fewer bytes than the `.txt` (about 6.6 GB for all 12 `.txt` files, 277 MB for the `.gz` copies, 166 MB for the `.zst` copies).

- `.gz`: made with `gzip -6`, unpacked with `gunzip` or `gzip -d`.
- `.zst`: made with `zstd -19 --long=27` (128 MiB window), unpacked with plain `zstd -d`, no extra flag needed.

| File | `.txt` bytes | `.txt.gz` bytes | `.txt.zst` bytes |
|---|---:|---:|---:|
| `gc-events-mbase-h1-hello.txt` | 714,405,089 | 25,247,571 | 17,198,788 |
| `gc-events-mbase-h1-post1m.txt` | 338,815,673 | 14,479,069 | 7,831,338 |
| `gc-events-mbase-h2-big64k.txt` | 805,821,430 | 31,832,054 | 20,566,424 |
| `gc-events-mbase-h2-post1m.txt` | 301,210,545 | 19,327,600 | 8,247,687 |
| `gc-events-mjv-h1-hello.txt` | 903,694,318 | 32,619,147 | 21,462,969 |
| `gc-events-mjv-h1-post1m.txt` | 302,056,260 | 12,075,224 | 6,674,960 |
| `gc-events-mjv-h2-big64k.txt` | 870,150,195 | 31,854,696 | 21,432,238 |
| `gc-events-mjv-h2-post1m.txt` | 302,771,423 | 20,161,225 | 9,968,202 |
| `gc-events-mpr-h1-hello.txt` | 767,019,764 | 26,826,719 | 18,369,280 |
| `gc-events-mpr-h1-post1m.txt` | 306,757,846 | 14,952,466 | 6,663,427 |
| `gc-events-mpr-h2-big64k.txt` | 725,201,107 | 28,723,532 | 18,720,332 |
| `gc-events-mpr-h2-post1m.txt` | 292,391,283 | 18,857,155 | 8,524,835 |
| **Total** | 6,630,294,933 | 276,956,458 | 165,660,480 |
