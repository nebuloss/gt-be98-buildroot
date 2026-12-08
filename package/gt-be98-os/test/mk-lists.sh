# SPDX-License-Identifier: GPL-2.0
# Sourced by the tests that check what gt-be98-os.mk installs (gw, net,
# coredump): the MEMBERS of its lists, never their layout. Each lane used to
# grep for its service next to a neighbour word ('gt-be98-lan gt-be98-gw
# gt-be98-net gt-be98-addr; do'), so every merge that moved a word broke a
# test while the image was right (dev-int 2026-12-08: the runlevel check of
# gw-test, two of net-test, coredump T10). Line breaks, continuations and
# order do not matter here; OpenRC orders services by their depend().
#   mk_list MK services|tools|boot|default   the words, one per line
#   mk_has MK KIND WORD                      yes | no
mk_list() {
	awk -v kind="$2" '
		# one logical line per make line: a trailing backslash continues it
		{ l = l $0; if (sub(/\\$/, "", l)) { l = l " "; next } }
		{ s = l; l = "" }
		function words(t,    n, w, i) { n = split(t, w, /[ \t]+/); for (i = 1; i <= n; i++) if (w[i] != "") print w[i] }
		kind == "services" && s ~ /^GT_BE98_OS_SERVICES[ \t]*=/ { sub(/^[^=]*=/, "", s); words(s) }
		function loopwords(var, dest,    t) {
			t = s; if (t !~ ("^[ \t]*for " var " in ") || index(t, dest) == 0) return
			sub("^[ \t]*for " var " in ", "", t); sub(/;[ \t]*do.*$/, "", t); words(t) }
		kind == "tools" { loopwords("f", "/usr/sbin/$$f") }
		kind == "boot" { loopwords("s", "/etc/runlevels/boot/$$s") }
		kind == "default" { loopwords("s", "/etc/runlevels/default/$$s") }
	' "$1"
}
mk_has() { mk_list "$1" "$2" | grep -qx -- "$3" && echo yes || echo no; }
