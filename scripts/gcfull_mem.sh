#!/bin/bash
# run one full trace while sampling peak RSS of beam
B=/workspace/bench-otp-11966; M=/tmp/bench11966-peak-$1-$2; echo 0 > $M
( while true; do r=$(ps -C beam.smp -o rss= | sort -n | tail -1); [ -n "$r" ] && [ "$r" -gt "$(cat $M)" ] && echo $r > $M; sleep 0.5; done ) &
W=$!
timeout 900 $B/gcfull_run.sh $1 $2
kill $W
echo "peak_rss_mb=$(( $(cat $M) / 1024 ))"
