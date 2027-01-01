#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Offline test of sbin/gt-be98-health (which addresses make a box reachable)
# and of the system logger's options:  sh test/gt-be98-health-test.sh
set -u
S=$(cd "$(dirname "$0")/../src" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0 n=0
check() { n=$((n + 1)); if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi; }
mkdir -p "$T/bin"; export FAKE="$T" GT_BE98_SYSNET="$T/net"
printf '#!/bin/sh\nn=0; while read -r d a; do n=$((n + 1)); echo "$n: $d    inet $a scope global $d"; done < "$FAKE/addrs"\n' > "$T/bin/ip"
printf '#!/bin/sh\n[ -e "$FAKE/nosshd" ] && exit 1\necho 77\n' > "$T/bin/pidof"
printf '#!/bin/sh\ncat "$FAKE/slot" 2>/dev/null\nexit 1\n' > "$T/bin/gt-be98-boot-other-slot"
chmod +x "$T/bin"/*; PATH="$T/bin:$PATH"
dev() { mkdir -p "$T/net/$1"; if [ "$2" = - ]; then rm -f "$T/net/$1/carrier"; else echo "$2" > "$T/net/$1/carrier"; fi; }	# NAME CARRIER
port() { mkdir -p "$T/net/$1/brif/$2"; }
h() { sh "$S/sbin/gt-be98-health" > "$T/out"; echo $?; }
slot() { [ -z "$1" ] && rm -f "$T/slot" || echo "booted slot 1, committed $1, sequence numbers 3,4" > "$T/slot"; }

: > "$T/addrs"; slot 2
check "no address: not healthy" 1 "$(h)"
dev rnr0 1; echo 'rnr0 10.0.0.5/24' > "$T/addrs"
check "the trunk's lease: healthy" 0 "$(h)"
touch "$T/nosshd"; check "no login service: not healthy" 1 "$(h)"; rm "$T/nosshd"
dev brwifi100004 -; mkdir -p "$T/net/brwifi100004/brif"; echo 'brwifi100004 192.168.40.1/24' > "$T/addrs"
check "trial start, only a gateway network's address, its bridge without a port: not healthy" 1 "$(h)"
check "  said" 1 "$(grep -c 'address: NONE on a link.*brwifi100004=192.168.40.1/24' "$T/out")"
slot 1; check "our slot committed: healthy as before" 0 "$(h)"
check "  said" 1 "$(grep -c 'no port with a link' "$T/out")"
slot ''; check "the slot is not known: healthy as before" 0 "$(h)"
slot 2; dev rnr0.40 0; port brwifi100004 rnr0.40; dev bcawl0 -; port brwifi100004 bcawl0
check "trial, ports without a link (cable out, radio down): not healthy" 1 "$(h)"
dev bcawl0 1; check "trial, a Wi-Fi network on the air is a link: healthy" 0 "$(h)"
dev bcawl0 0; dev rnr0.40 1; check "trial, the VLAN port has a link: healthy" 0 "$(h)"
dev rnr0.40 0; echo 'rnr0 10.0.0.5/24' >> "$T/addrs"
check "trial, a dead bridge beside the trunk's lease: healthy" 0 "$(h)"

# the system logger takes nothing from the network
check "syslogd: -s, and the build's options after it" "-F -l -s -r 1M:4" "$(SYSLOGD_OPTS='-r 1M:4'; . "$S/init.d/syslogd"; echo "$command_args")"
if [ $fail = 0 ]; then echo "ALL OK ($n checks)"; else echo FAILED; fi
exit $fail
