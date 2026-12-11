#!/bin/bash
# usage: gcfull_run.sh <mbase|mpr|mjv> <h1-post1m|h2-post1m|h1-hello|h2-big64k>
V=$1; S=$2; B=/workspace/bench-otp-11966
case $V in mjv) CB=cowboy-jv; SV=srv-jv;; m*) CB=cowboy-m; SV=srv-m;; *) CB=cowboy; SV=srv;; esac
ss -ltn | grep -q ":8089 " && { echo PORT-BUSY; exit 1; }
taskset -c 0-3 $B/otp-$V/bin/erl -noshell +S 4:4 -pa $B/$CB/ebin $B/$CB/deps/*/ebin $B/$SV -s perf_srv start > /tmp/bench11966-gcf-$V.log 2>&1 &
P=$!; U=http://127.0.0.1:8089
for i in $(seq 1 50); do curl -s -o /dev/null $U/hello && break; sleep 0.1; done
case $S in
 h1-post1m) taskset -c 4-7 wrk -t4 -c16 -d12s -s $B/srv/post1m.lua $U/post > /tmp/bench11966-gcfw.out &;;
 h2-post1m) taskset -c 4-7 h2load -t4 -c16 -m4 -D 12 -d $B/srv/body1m.bin $U/post > /tmp/bench11966-gcfw.out &;;
 h1-hello) taskset -c 4-7 wrk -t4 -c50 -d12s $U/hello > /tmp/bench11966-gcfw.out &;;
 h2-big64k) taskset -c 4-7 h2load -t4 -c16 -m10 -D 12 $U/big > /tmp/bench11966-gcfw.out &;;
esac
L=$!; sleep 4; R=$(curl -s -m 600 $U/gcfull/$V/$S); wait $L
kill $P; wait $P 2>/dev/null
echo "$V $S $R $(grep -E 'Requests/sec|^finished' /tmp/bench11966-gcfw.out | tr -s ' ')"
