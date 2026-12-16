#!/bin/sh
# shellcheck shell=busybox
# SPDX-License-Identifier: GPL-2.0
# Offline test of sbin/gt-be98-capture (no device, no root):
#   sh test/gt-be98-capture-test.sh
# A fake sysfs (flags, phy80211/name), fake iw/ip that log their arguments and
# create/delete/raise the fake netdevs, a fake tcpdump that writes a pcap
# header then FAKE_RATE bytes per tick until TERM, a fake sleep (fast) and df.
set -u
here=$(cd "$(dirname "$0")" && pwd)
C="$here/../src/sbin/gt-be98-capture"
SH=${SH:-sh}
T=$(mktemp -d)
trap '[ -n "${KEEP:-}" ] || rm -rf "$T"' EXIT
fail=0 n=0
check() {	# name expected actual
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi
}
S=$T/sys B=$T/bin
mkdir -p "$B" "$T/run/gt-be98-wifi/gen" "$T/out" "$T/usb"
netdev() {	# netdev NAME FLAGS [PHY]
	mkdir -p "$S/$1"
	echo "$2" > "$S/$1/flags"
	[ -z "${3:-}" ] || { mkdir -p "$S/$1/phy80211"; echo "$3" > "$S/$1/phy80211/name"; }
}
cat > "$B/iw" <<EOF
#!/bin/sh
echo "iw \$*" >> "$T/cmd.log"
[ "\${FAKE_IW_FAIL:-}" = "\$3" ] && exit 1
case "\$*" in
phy\ *\ interface\ add\ *) mkdir -p "$S/\$5"; echo 0x1002 > "$S/\$5/flags" ;;
dev\ *\ del) rm -rf "$S/\$2" ;;
esac
exit 0
EOF
cat > "$B/ip" <<EOF
#!/bin/sh
echo "ip \$*" >> "$T/cmd.log"
[ "\$5" = up ] && [ "\${FAKE_UP_FAIL:-0}" = 1 ] && exit 2
[ "\$5" = up ] && echo 0x1003 > "$S/\$4/flags"
[ "\$5" = down ] && echo 0x1002 > "$S/\$4/flags"
exit 0
EOF
cat > "$B/tcpdump" <<EOF
#!/bin/sh
echo "tcpdump \$*" >> "$T/cmd.log"
[ "\${FAKE_TD_FAIL:-0}" = 1 ] && { echo "tcpdump: fake failure" >&2; exit 1; }
while [ \$# -gt 0 ]; do [ "\$1" = -w ] && f=\$2; shift; done
trap 'echo TERM >> "$T/cmd.log"; exit 0' TERM
printf '%024d' 0 > "\$f"
i=0
while [ \$i -lt \${FAKE_TICKS:-100000} ]; do
	head -c \${FAKE_RATE:-100} /dev/zero >> "\$f"
	sleep 0.01
	i=\$((i + 1))
done
exit 0
EOF
printf '#!/bin/sh\nsleep 0.02\n' > "$B/sleep"
cat > "$B/df" <<'EOF'
#!/bin/sh
echo "Filesystem 1K-blocks Used Available Use% Mounted on"
echo "x 1 1 ${FAKE_FREE:-10000000} 1% /"
EOF
chmod +x "$B"/*
: > "$T/mounts"

cap() {	# cap ARGS...: stdout to $T/o, stderr to $T/e
	: > "$T/cmd.log"
	GT_BE98_SYSNET="$S" GT_BE98_RUN="$T/run" GT_BE98_MOUNTS="$T/mounts" GT_BE98_TCPDUMP="$B/tcpdump" \
		GT_BE98_IW="$B/iw" GT_BE98_IP="$B/ip" GT_BE98_DF="$B/df" GT_BE98_SLEEP="$B/sleep" \
		$SH "$C" "$@" > "$T/o" 2> "$T/e"
}
has() { grep -q -- "$1" "$2" && echo yes || echo no; }

# radios: 5gl serving (up), 2g idle, 6g idle sharing a wiphy with 5gh (MLO)
netdev bcawl0 0x1003 phy0
netdev bcawl3 0x1002 phy3
netdev bcawl2 0x1002 phy1
netdev bcawl1 0x1003 phy1

# 1. a serving radio is refused, nothing created, tcpdump never run
cap -o "$T/out" 5gl
check "serving radio: refused (exit 1), monitor=1 named, nothing run" "1|yes|" "$?|$(has 'monitor=1' "$T/e")|$(cat "$T/cmd.log")"

# 2. idle radio without -c: refused
cap -o "$T/out" 2g
check "idle radio, no -c: refused, asks for -c" "1|yes|" "$?|$(has '\-c MHz' "$T/e")|$(cat "$T/cmd.log")"

# 3. idle radio, one-off monitor: created, up, tuned, captured, deleted
cap -t 2 -o "$T/out" -c 2437 2g
rc=$? f=$(cat "$T/o")
check "one-off: exit 0, the file is printed and exists" "0|yes" "$rc|$([ -s "$f" ] && echo yes || echo no)"
check "one-off: the file name carries the radio" "yes" "$(case $f in "$T/out/gt-be98-capture-bcawl3-"*.pcap) echo yes ;; *) echo no ;; esac)"
check "one-off: iw/ip/tcpdump sequence" \
	"iw phy phy3 interface add bcawl3cap type monitor|ip link set dev bcawl3cap up|iw dev bcawl3cap set freq 2437 HT20|tcpdump -i bcawl3cap -y IEEE802_11_RADIO -s 0 -U -w $f|TERM|ip link set dev bcawl3cap down|iw dev bcawl3cap del" \
	"$(tr '\n' '|' < "$T/cmd.log" | sed 's/|$//')"
check "one-off: the temporary monitor is gone, the time limit named" "no|yes" "$([ -e "$S/bcawl3cap" ] && echo yes || echo no)|$(has 'time limit (2 s)' "$T/e")"

# 4. a wide channel and a filter
cap -t 1 -o "$T/out" -c 5180/80/5210 bcawl3 type mgt subtype beacon
check "width 80: set freq F 80 C; the filter reaches tcpdump" "0|yes|yes" \
	"$?|$(has 'set freq 5180 80 5210' "$T/cmd.log")|$(has '\.pcap type mgt subtype beacon$' "$T/cmd.log")"
cap -t 1 -o "$T/out" -c 5180/80 2g
check "width 80 without a centre: usage" "2|" "$?|$(grep tcpdump "$T/cmd.log")"
cap -t 1 -o "$T/out" -c 5180/30/5190 2g
check "width 30: usage" "2" "$?"

# 5. the radio's own monitor (monitor=1): used as is, -c refused, never deleted
netdev bcawl0mon 0x1003
cap -t 1 -o "$T/out" 5gl
check "monitor=1 radio: captures on <dev>mon, no iw/ip" "0|tcpdump -i bcawl0mon|yes" \
	"$?|$(cut -d' ' -f1-3 "$T/cmd.log" | head -n 1)|$([ -e "$S/bcawl0mon" ] && echo yes || echo no)"
check "monitor=1 radio: no iw or ip call" "0" "$(grep -c -E '^(iw|ip) ' "$T/cmd.log")"
cap -t 1 -o "$T/out" bcawl0mon
check "the monitor netdev named directly" "0|yes" "$?|$(has 'tcpdump -i bcawl0mon' "$T/cmd.log")"
cap -t 1 -o "$T/out" -c 5180 5gl
check "monitor=1 radio with -c: refused" "1|yes" "$?|$(has '\-c refused' "$T/e")"
echo 0x1002 > "$S/bcawl0mon/flags"
cap -t 1 -o "$T/out" 5gl
check "monitor=1 radio whose monitor is down: refused" "1|yes" "$?|$(has 'is down' "$T/e")"
rm -rf "$S/bcawl0mon"

# 6. a radio sharing its wiphy (the MLO build): no one-off monitor
cap -t 1 -o "$T/out" -c 5955 6g
check "shared wiphy: refused, nothing created" "1|yes|" "$?|$(has 'shares wiphy' "$T/e")|$(cat "$T/cmd.log")"

# 7. size limit
FAKE_RATE=20000 cap -t 100 -m 1 -o "$T/out" -c 2412 2g
rc=$? f=$(cat "$T/o")
check "size limit: stopped on 1 MB long before 100 s" "0|yes|yes" "$rc|$(has 'size limit (1 MB)' "$T/e")|$([ "$(wc -c < "$f")" -ge 1048576 ] && echo yes || echo no)"

# 8. free space: the limit capped to half of it, refused under 2 MB
FAKE_FREE=4096 cap -t 1 -m 500 -o "$T/out" -c 2412 2g
check "free 4 MB: -m 500 capped to 2" "0|yes" "$?|$(has 'capped to 2 MB' "$T/e")"
FAKE_FREE=2000 cap -t 1 -o "$T/out" -c 2412 2g
check "free under 2 MB: refused, the one-off monitor removed" "1|yes|no" "$?|$(has 'less than 2 MB' "$T/e")|$([ -e "$S/bcawl3cap" ] && echo yes || echo no)"

# 9. the directory: a writable USB mount, else /tmp's rule (64 MB)
echo "/dev/sda1 $T/usb vfat rw,relatime 0 0" > "$T/mounts"
echo "/dev/sdb1 $T/ro squashfs ro,relatime 0 0" >> "$T/mounts"
cap -t 1 -c 2412 2g; cp "$T/e" "$T/usb.e"
check "no -o: the writable USB mount" "0|yes" "$?|$(case $(cat "$T/o") in "$T/usb/"*) echo yes ;; *) echo no ;; esac)"
check "USB: the default limit is 1024 MB" "yes" "$(has "at most 1 s and 1024 MB" "$T/usb.e")"
cap -t 1 -o "$T/usb" -c 2412 2g
check "-o on the USB disk: the 64 MB default (only the disk found is 1024)" "yes" "$(has 'and 64 MB' "$T/e")"
: > "$T/mounts"

# 10. failures unwind
FAKE_UP_FAIL=1 cap -t 1 -o "$T/out" -c 2412 2g
check "up refused: exit 1, the one-off monitor deleted, no tcpdump" "1|no|no" \
	"$?|$([ -e "$S/bcawl3cap" ] && echo yes || echo no)|$(has tcpdump "$T/cmd.log")"
FAKE_IW_FAIL=set cap -t 1 -o "$T/out" -c 2412 2g
check "channel refused: exit 1, deleted" "1|no" "$?|$([ -e "$S/bcawl3cap" ] && echo yes || echo no)"
FAKE_TD_FAIL=1 cap -t 5 -o "$T/out" -c 2412 2g
check "tcpdump fails: exit 1, said, monitor deleted, no empty file left" "1|yes|no|0" \
	"$?|$(has 'tcpdump failed' "$T/e")|$([ -e "$S/bcawl3cap" ] && echo yes || echo no)|$(find "$T/out" -name '*.pcap' -size 0 | wc -l)"
FAKE_TICKS=3 cap -t 50 -o "$T/out" -c 2412 2g
check "tcpdump ends by itself: exit 0, said" "0|yes" "$?|$(has 'tcpdump ended' "$T/e")"
mkdir -p "$S/bcawl3cap"; cap -t 1 -o "$T/out" -c 2412 2g
check "a capture already runs (bcawl3cap exists): refused, not deleted" "1|yes" "$?|$([ -e "$S/bcawl3cap" ] && echo yes || echo no)"
rm -rf "$S/bcawl3cap"

# 11. usage
cap; check "no radio: usage" "2" "$?"
cap -t 0 2g; check "-t 0: usage" "2" "$?"
cap -t 86401 2g; check "-t over a day: usage" "2" "$?"
cap -m x 2g; check "-m not a number: usage" "2" "$?"
cap wlan0; check "unknown radio: usage" "2" "$?"
cap -o "$T/nowhere" -c 2412 2g; check "-o not a directory: refused, deleted" "1|no" "$?|$([ -e "$S/bcawl3cap" ] && echo yes || echo no)"

echo "$n checks"
exit $fail
