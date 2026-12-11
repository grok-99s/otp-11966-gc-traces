#!/bin/bash
# usage: run.sh <base|pr> <scenario>   -> one result line
V=$1; S=$2; B=/workspace/bench-otp-11966; D=${DUR:-20}; WU=5
ss -ltn | grep -q ":8089 " && { echo "$V $S PORT-BUSY"; exit 1; }
case $V in mjv) CB=cowboy-jv; SV=srv-jv;; m*) CB=cowboy-m; SV=srv-m;; *) CB=cowboy; SV=srv;; esac
taskset -c 0-3 $B/otp-$V/bin/erl -noshell +S 4:4 -pa $B/$CB/ebin $B/$CB/deps/*/ebin $B/$SV -s perf_srv start > /tmp/bench11966-$V.log 2>&1 &
P=$!
sleep 0.3; BP=$(pgrep -P $P beam.smp || echo $P)
for i in $(seq 1 50); do curl -s -o /dev/null http://127.0.0.1:8089/hello && break; sleep 0.1; done
U=http://127.0.0.1:8089
W="taskset -c 4-7 wrk -t4 --latency"
H="taskset -c 4-7 h2load -t4"
LOG=/tmp/bench11966-h2.log; rm -f $LOG
stats() { curl -s $U/stats; }
p99log() { awk '{print $3}' $LOG | sort -n | awk '{a[NR]=$1} END{i=int(NR*0.99); if(i<1)i=1; printf "%.2fms", a[i]/1000}'; }
wrkrun() { $W "$@" > /tmp/bench11966-wrk.out; R=$(awk '/Requests\/sec/{print $2}' /tmp/bench11966-wrk.out); P99=$(awk '$1=="99%"{print $2}' /tmp/bench11966-wrk.out); }
h2run() { $H "$@" --log-file=$LOG > /tmp/bench11966-h2.out; R=$(awk '/^finished/{print $4}' /tmp/bench11966-h2.out); P99=$(p99log); rm -f $LOG; }
case $S in
 h1-hello)  $W -c50 -d${WU}s $U/hello >/dev/null; S0=$(stats); wrkrun -c50 -d${D}s $U/hello;;
 h1-big64k) $W -c50 -d${WU}s $U/big >/dev/null; S0=$(stats); wrkrun -c50 -d${D}s $U/big;;
 h1-post1m) $W -c16 -d${WU}s -s $B/srv/post1m.lua $U/post >/dev/null; S0=$(stats); wrkrun -c16 -d${D}s -s $B/srv/post1m.lua $U/post;;
 h2-hello)  $H -c50 -m10 -D $WU $U/hello >/dev/null; S0=$(stats); h2run -c50 -m10 -D $D $U/hello;;
 h2-big64k) $H -c16 -m10 -D $WU $U/big >/dev/null; S0=$(stats); h2run -c16 -m10 -D $D $U/big;;
 h2-post1m) $H -c16 -m4 -D $WU -d $B/srv/body1m.bin $U/post >/dev/null; S0=$(stats); h2run -c16 -m4 -D $D -d $B/srv/body1m.bin $U/post;;
esac
S1=$(stats)
RSS=$(awk '/VmRSS/{print $2}' /proc/$BP/status); HWM=$(awk '/VmHWM/{print $2}' /proc/$BP/status)
kill $P; wait $P 2>/dev/null
g0=$(echo "$S0" | sed 's/.*gcs=\([0-9]*\).*/\1/'); g1=$(echo "$S1" | sed 's/.*gcs=\([0-9]*\).*/\1/')
w0=$(echo "$S0" | sed 's/.*words_reclaimed=\([0-9]*\).*/\1/'); w1=$(echo "$S1" | sed 's/.*words_reclaimed=\([0-9]*\).*/\1/')
echo "$V $S rps=$R p99=$P99 gcs=$((g1-g0)) words=$((w1-w0)) rss_kb=$RSS hwm_kb=$HWM $(echo "$S1" | awk '{print $3,$4,$5}')"
