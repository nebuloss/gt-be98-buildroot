#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# The board descriptor changes nothing on the GT-BE98: the Wi-Fi generator's
# outputs (plan, hostapd and wpa_supplicant files, slots, stdout, stderr, rc)
# for every network list the generator test feeds it are byte-identical
# between an OLD generator (before the descriptor) and this one:
#   (a) this one, no descriptor
#   (b) this one, the GT-BE98's descriptor (/etc/gt-be98-board.conf)
#   (c) as (b) plus the -d the Wi-Fi service now passes from the descriptor
#       (a run that gave no -d of its own; the old service passed none)
#   bash test/gt-be98-board-identity.sh OLD_GENERATOR [OUT_DIR]
# The corpus: a recording wrapper stands in for the generator while
# test/gt-be98-wifi-gen-test.sh runs (every gen call: its argument list, its
# input files, its GT_BE98_* environment), plus the shipped example list.
# Then each case is replayed through the old and the new generator in the
# same paths. Prints one line per mismatch and a summary; rc 1 on any.
set -u
here=$(cd "$(dirname "$0")" && pwd)
OLD=$(cd "$(dirname "${1:?old generator}")" && pwd)/$(basename "$1")
NEW=${NEW_GEN:-$here/../src/sbin/gt-be98-wifi-gen}	# NEW_GEN: a mutant (the positive control)
GCONF=$here/../src/board/gt-be98/board.conf
W=${2:-$(mktemp -d)}
mkdir -p "$W"
C=$W/corpus
if [ "${REUSE:-0}" = 1 ] && [ -d "$C" ]; then	# REUSE=1: replay the corpus already recorded in OUT_DIR
	:
else
rm -rf "$C" "$W/x"; mkdir -p "$C" "$W/x/test" "$W/x/src"
# a copy of the package tree whose generator is the recorder
cp -r "$here/../src/." "$W/x/src/"
cp "$here/gt-be98-wifi-gen-test.sh" "$W/x/test/"
cat > "$W/x/src/sbin/gt-be98-wifi-gen" <<REC
#!/bin/sh
# recorder: case dir = argv (NUL-separated, input files copied), env, then the real generator
n=\$(ls "$C" | wc -l); d="$C/\$n"; mkdir -p "\$d/in"
env | grep '^GT_BE98_' | sort > "\$d/env"
i=0
for a in "\$@"; do
	i=\$((i + 1))
	if [ -f "\$a" ]; then cp "\$a" "\$d/in/\$i"; printf '%s\\0' "@IN\$i@\$a"
	else printf '%s\\0' "\$a"; fi
done > "\$d/argv"
exec "$NEW" "\$@"
REC
chmod +x "$W/x/src/sbin/gt-be98-wifi-gen"
(cd "$W/x/test" && nice -n 19 sh ./gt-be98-wifi-gen-test.sh > "$W/gentest.out" 2>&1)
grep -q '^ALL OK\|ok, 0 failed' "$W/gentest.out" || tail -n 3 "$W/gentest.out"
# the shipped example list (as the service would run it: -n -o -s)
n=$(ls "$C" | wc -l); mkdir -p "$C/$n/in"; : > "$C/$n/env"
cp "$here/../src/etc/hostapd/networks.conf.example" "$C/$n/in/2"
printf '%s\0' -n "@IN2@/tmp/gt-be98-ident-ex.conf" -o /tmp/gt-be98-ident-ex.out > "$C/$n/argv"
fi

# replay case $1 with generator $2 (extra args $3...) into $W/r/$tag
replay() {
	local c=$1 g=$2 tag=$3; shift 3
	local d="$C/$c" r="$W/r/$tag" a i=0 set_env
	rm -rf "$r"; mkdir -p "$r"
	# restore the input files at their recorded paths, fresh for every run
	set --
	while IFS= read -r -d '' a; do
		case "$a" in @IN*@*)
			i=${a#@IN}; i=${i%%@*}; a=${a#@IN*@}
			mkdir -p "$(dirname "$a")"; cp "$d/in/$i" "$a" ;;
		esac
		set -- "$@" "$a"
	done < "$d/argv"
	# the output dir (-o): fresh; the slots file (-s): as recorded (a copy
	# of the recorded input, or none: a previous replay's must not leak in)
	local o='' prev=''
	for a in "$@"; do [ "$prev" = -o ] && o=$a; prev=$a; done
	[ -z "$o" ] || rm -rf "$o"
	prev=''; i=0
	while IFS= read -r -d '' a; do
		case "$a" in @IN*@*) ;; *) [ "$prev" = -s ] && rm -f "$a" ;; esac
		prev=$a
	done < "$d/argv"
	( while IFS= read -r a; do export "${a%%=*}=${a#*=}"; done < "$d/env"
	  GT_BE98_BOARD_CONF=$BCONF exec sh "$g" "$@" ) > "$r/stdout" 2> "$r/stderr"
	echo $? > "$r/rc"
	[ -z "$o" ] || [ ! -d "$o" ] || cp -r "$o" "$r/out"
	prev=''
	for a in "$@"; do [ "$prev" = -s ] && [ -f "$a" ] && cp "$a" "$r/slots"; prev=$a; done
}
bad=0 total=0 withd=0
RADIOS=$(sed -n 's/^WIFI_RADIOS="\(.*\)"$/\1/p' "$GCONF")
for c in $(ls "$C" | sort -n | head -n "${LIMIT:-999999}"); do	# LIMIT: the first N cases
	total=$((total + 1))
	hasd=no; tr '\0' '\n' < "$C/$c/argv" | grep -qx -- -d && hasd=yes
	BCONF=/nonexistent replay "$c" "$OLD" old
	for mode in a b c; do
		case $mode in
		a) BCONF=/nonexistent ;;
		b|c) BCONF=$GCONF ;;
		esac
		if [ $mode = c ]; then
			[ $hasd = no ] || continue
			# -d "<radios>": a single argument with spaces, passed via the argv file
			cp "$C/$c/argv" "$W/argv.save"
			printf '%s\0' -d "$RADIOS" >> "$C/$c/argv"
			withd=$((withd + 1))
		fi
		replay "$c" "$NEW" "new$mode"
		[ $mode = c ] && mv -f "$W/argv.save" "$C/$c/argv"
		if ! diff -r "$W/r/old" "$W/r/new$mode" > "$W/diff" 2>&1; then
			bad=$((bad + 1)); echo "MISMATCH case $c mode $mode: $(head -c 300 "$W/diff" | tr '\n' ' ')"
		fi
	done
done
echo "board identity: $total cases (old vs new: no descriptor, the GT-BE98 descriptor, + the service's -d on $withd), $bad mismatch(es)"
[ $bad = 0 ]
