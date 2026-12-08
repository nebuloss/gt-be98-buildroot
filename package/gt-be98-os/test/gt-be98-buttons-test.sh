#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Offline test of src/buttons.c (gt-be98-buttons), compiled for the host:
#   sh test/gt-be98-buttons-test.sh
# Replays a file of struct input_event records (-d, -n: print instead of run).
# Needs a host C compiler and python3 (to write the records); skips without.
set -u
here=$(cd "$(dirname "$0")" && pwd)
CC=${CC:-cc}
command -v "$CC" > /dev/null 2>&1 || { echo "skip: no host C compiler"; exit 0; }
command -v python3 > /dev/null 2>&1 || { echo "skip: no python3"; exit 0; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0 n=0
check() {	# name expected actual
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi
}
"$CC" -O2 -Wall -Wextra -Werror -o "$T/b" "$here/../src/buttons.c" || { echo "FAIL: build"; exit 1; }
# ev FILE "sec type code value" ...: native struct input_event (timeval + u16 u16 s32)
ev() {
	f=$1; shift
	python3 -c '
import struct, sys
out = open(sys.argv[1], "wb")
for r in sys.argv[2:]:
    s, t, c, v = (int(x, 0) for x in r.split())
    out.write(struct.pack("@llHHi", s, 0, t, c, v))
' "$f" "$@"
}
# EV_KEY 1, EV_SYN 0, KEY_WPS_BUTTON 0x211, KEY_RESTART 0x198
ev "$T/e1" "10 1 0x211 1" "10 0 0 0" "10 1 0x211 0" "11 1 0x211 1" "11 1 0x211 0" \
	"12 1 0x198 1" "14 1 0x211 1" "14 1 0x211 2" "14 1 0x211 0" "20 1 0x211 1"
out=$("$T/b" -n -d "$T/e1"); rc=$?
check "presses at 10, 11 (guard), 14, 20: three runs; release, autorepeat, another key, EV_SYN ignored" "0 3" "$rc $(echo "$out" | grep -c '^run /usr/sbin/gt-be98-wps button$')"
out=$("$T/b" -n -g 0 -d "$T/e1")
check "-g 0: every press runs (4)" 4 "$(echo "$out" | grep -c '^run ')"
out=$("$T/b" -n -c 'echo hi' -d "$T/e1" | head -n 1)
check "-c: the given command" "run echo hi" "$out"
"$T/b" -n -d "$T/none" 2> /dev/null; check "a missing device: exit 1" 1 $?
ev "$T/e2" "1 1 0x211 1"; head -c 10 "$T/e2" > "$T/e3"
"$T/b" -n -d "$T/e3" 2> /dev/null; check "a short record: exit 1" 1 $?
"$T/b" -Z 2> /dev/null; check "usage: exit 2" 2 $?
# a real run (no -n): the command is executed, detached
ev "$T/e4" "5 1 0x211 1"
"$T/b" -c "touch $T/ran" -d "$T/e4"; sleep 1
check "without -n the command runs" yes "$([ -f "$T/ran" ] && echo yes || echo no)"
if [ $fail = 0 ]; then echo "ALL OK ($n checks)"; else echo "FAILED"; fi
exit $fail
