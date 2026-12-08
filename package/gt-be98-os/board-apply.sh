#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# board-apply.sh BOARD_DIR TARGET_DIR: the board's descriptor and data into
# the target (gt-be98-os.mk, target-finalize, before apply-local-conf.sh, so
# the local configuration still overrides a conf.d value):
#  - BOARD_DIR/board.conf     -> /etc/gt-be98-board.conf (0644), checked
#                                with gt-be98-board check
#  - BOARD_DIR/conf.d/<file>  each KEY=value line replaces the KEY= line of
#                                /etc/conf.d/<file> (the first one), or is
#                                appended; comments are not copied
#  - BOARD_DIR/rootfs/...     installed as is (0644; 0600 under
#                                etc/hostapd: network lists hold passphrases)
#  - OS_SERVICES of board.conf  linked into the default runlevel
# Exit 1 on any error: the build stops.
set -eu
B=$1 T=$2
die() { echo "board-apply: $*" >&2; exit 1; }
[ -f "$B/board.conf" ] || die "$B/board.conf missing"
sh "$(dirname "$0")/src/sbin/gt-be98-board" -f "$B/board.conf" check || die "$B/board.conf refused"
install -D -m 0644 "$B/board.conf" "$T/etc/gt-be98-board.conf"
if [ -d "$B/conf.d" ]; then
	for c in "$B"/conf.d/*; do
		[ -f "$c" ] || continue
		f=$T/etc/conf.d/${c##*/}
		[ -f "$f" ] || die "$c: the image has no /etc/conf.d/${c##*/}"
		grep -v '^[[:space:]]*\(#\|$\)' "$c" | while IFS= read -r l; do
			k=${l%%=*}
			case "$k" in ''|*[!A-Za-z0-9_]*) die "$c: not a KEY=value line: $l" ;; esac
			if grep -q "^$k=" "$f"; then
				awk -v k="$k" -v l="$l" 'BEGIN { n = length(k) + 1 }
					!d && substr($0, 1, n) == k "=" { print l; d = 1; next } { print }' "$f" > "$f.new"
				mv -f "$f.new" "$f"
			else
				printf '%s\n' "$l" >> "$f"
			fi
			[ "$(grep -c "^$k=" "$f")" -ge 1 ] && grep -qxF "$l" "$f" || die "$f: $k not set"
		done
	done
fi
if [ -d "$B/rootfs" ]; then
	(cd "$B/rootfs" && find . -type f) | while IFS= read -r r; do
		r=${r#./}
		m=0644; case "$r" in etc/hostapd/*) m=0600 ;; esac
		install -D -m "$m" "$B/rootfs/$r" "$T/$r"
	done
fi
svc=$(sed -n 's/^OS_SERVICES="\([a-z0-9 -]*\)"$/\1/p' "$B/board.conf" | tail -n1)
for s in $svc; do
	[ -f "$T/etc/init.d/$s" ] || die "OS_SERVICES: no /etc/init.d/$s"
	ln -sfn "/etc/init.d/$s" "$T/etc/runlevels/default/$s"
done
exit 0
