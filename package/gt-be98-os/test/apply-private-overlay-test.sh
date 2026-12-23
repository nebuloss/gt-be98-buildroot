#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Host test of the private overlay (package/gt-be98-os/apply-private-overlay.sh)
# and of the release stops around it, on fake target trees (no Buildroot, no
# root):
#   sh package/gt-be98-os/test/apply-private-overlay-test.sh
# Every refusal has a twin that must be accepted.
set -u
here=$(cd "$(dirname "$0")" && pwd)
A=${APO:-$here/../apply-private-overlay.sh}
TOP=$here/../../..
RC=${RCHK:-$TOP/board/gt-be98-mainline/release-check.sh}
BS=${BSH:-$TOP/board/gt-be98-mainline/build.sh}
PI=${PISH:-$TOP/board/gt-be98-mainline/post-image.sh}
MK=${OSMK:-$here/../gt-be98-os.mk}
T=$(mktemp -d)
trap 'rm -rf "${T:?}"' EXIT
pass=0 fail=0 n=0
ok() { pass=$((pass + 1)); echo "ok   $*"; }
ko() { fail=$((fail + 1)); echo "FAIL $*"; }
M=etc/gt-be98-private-overlay

new() {	# fresh target, build directory, overlay, configuration
	n=$((n + 1)); W=$T/$n; TD=$W/target BD=$W/build O=$W/ov
	mkdir -p "$TD/etc/init.d" "$TD/usr/sbin" "$BD" "$O/root/etc/init.d" "$O/root/opt/x" "$O/root/etc/runlevels/default"
	chmod 700 "$O"
	echo 'release-mode no' > "$TD/etc/gt-be98-release"; echo own > "$TD/etc/init.d/sshd"
	echo A > "$O/root/opt/x/a.bin"; chmod 600 "$O/root/opt/x/a.bin"
	echo S > "$O/root/etc/init.d/extra"; chmod 755 "$O/root/etc/init.d/extra"
	ln -s /etc/init.d/extra "$O/root/etc/runlevels/default/extra"
	echo "PRIVATE_OVERLAY=$O" > "$W/conf"
}
run() {	# release(y|"") -> rc, output in $W/out
	GT_BE98_LOCAL_CONF=$W/conf TARGET_DIR=$TD BUILD_DIR=$BD GT_BE98_RELEASE=$1 sh "$A" > "$W/out" 2>&1
}
snap() { (cd "$TD" && find . -printf '%p %m %l %s\n' | sort; find . -type f -exec sha256sum {} + | sort); }
yes_() { if run "${2-}"; then ok "$1"; else ko "$1: refused: $(cat "$W/out")"; fi; }
no_() {	# text, words the refusal must have, release
	if run "${3-}"; then ko "$1: accepted"; elif grep -q -- "$2" "$W/out"; then ok "$1"; else ko "$1: refused for another reason: $(cat "$W/out")"; fi
}

# 1. no key: nothing changes, in a lab and in a release build
for r in "" y; do
	new; : > "$W/conf"; snap > "$W/a"; run "$r"; c=$?; snap > "$W/b"
	[ $c = 0 ] && cmp -s "$W/a" "$W/b" && [ ! -s "$W/out" ] && [ -z "$(ls "$BD")" ] && ok "no key (release '$r'): target, build directory and output untouched" || ko "no key (release '$r'): $(cat "$W/out")"
done
# 2. added, with modes and links, marker, list
new; yes_ "an overlay is added"
[ "$(stat -c %a "$TD/opt/x/a.bin")" = 600 ] && [ "$(stat -c %a "$TD/etc/init.d/extra")" = 755 ] && ok "modes kept" || ko "modes: $(stat -c '%n %a' "$TD/opt/x/a.bin" "$TD/etc/init.d/extra")"
[ "$(readlink "$TD/etc/runlevels/default/extra")" = /etc/init.d/extra ] && ok "a link stays a link" || ko "link lost"
[ -s "$TD/$M" ] && ! grep -qE 'a\.bin|extra' "$TD/$M" && ok "marker written, it names no file" || ko "marker: $(cat "$TD/$M" 2>&1)"
[ "$(cat "$BD/gt-be98-private-overlay.list")" = "etc/init.d/extra
etc/runlevels/default/extra
opt/x/a.bin" ] && ok "the list holds what was added" || ko "list: $(cat "$BD/gt-be98-private-overlay.list")"
grep -q 'NEVER PUBLISH' "$W/out" && ok "the build says so" || ko "silent"
# 3. a rebuild of the same output directory
echo B2 > "$O/root/opt/x/a.bin"; echo N > "$O/root/opt/x/new"; ln -sfn /etc/init.d/other "$O/root/etc/runlevels/default/extra"
yes_ "a rebuild refreshes its own files and takes a new one"
[ "$(cat "$TD/opt/x/a.bin" "$TD/opt/x/new")" = "B2
N" ] && [ "$(readlink "$TD/etc/runlevels/default/extra")" = /etc/init.d/other ] && ok "the new contents are there" || ko "stale contents"
mv "$O/root/opt/x/new" "$W/gone"; no_ "a file that left the overlay stops the rebuild" 'no longer in the overlay'
[ -e "$TD/opt/x/new" ] && ok "nothing was deleted" || ko "a file was deleted"
new; run ""; : > "$W/conf"; no_ "the key gone, the files still there: refused" 'PRIVATE_OVERLAY is not set'
new; run ""; mv "$BD/gt-be98-private-overlay.list" "$W/l"; no_ "a marker without its list: refused" 'no list of what was added'
new; run ""; mv "$O/root/etc/runlevels/default/extra" "$W/lnk"; echo f > "$O/root/etc/runlevels/default/extra"; no_ "a link that became a file: refused" 'changed places'
# 4. refusals
new; echo mine > "$O/root/etc/init.d/sshd"; no_ "a path the image has: refused" 'the image has it already'
[ "$(cat "$TD/etc/init.d/sshd")" = own ] && [ ! -e "$TD/$M" ] && ok "and nothing was changed" || ko "the target was changed"
new; chmod 750 "$O"; no_ "a directory others can read: refused" 'must be 700'
new; mkfifo "$O/root/opt/x/p"; no_ "a special file: refused" 'only files, directories'
new; echo x > "$O/root/opt/x/a b"; no_ "a name with a space: refused" 'unexpected characters'
new; echo x > "$O/root/opt/x/a\$b"; no_ "a name with a dollar sign: refused" 'unexpected characters'
new; echo "PRIVATE_OVERLAY=ov" > "$W/conf"; no_ "a relative path: refused" 'absolute path'
new; echo "PRIVATE_OVERLAY=$W/none" > "$W/conf"; no_ "a missing directory: refused" 'no directory with root/'
new; ln -s "$O" "$W/lnk"; echo "PRIVATE_OVERLAY=$W/lnk" > "$W/conf"; no_ "a link to the directory: refused" 'no directory with root/'
new; mv "$O/root" "$O/r2"; mkdir "$O/root"; no_ "an empty overlay: refused" 'is empty'
if command -v git > /dev/null 2>&1; then new; git init -q "$W" 2> /dev/null; no_ "inside a git work tree: refused" 'inside a git repository'; fi
# 5. the overlay's own scripts
new; printf '#!/bin/sh\n[ -d "$TARGET_DIR" ] && [ -d "$BUILD_DIR" ] && [ ! -e "$TARGET_DIR/opt/x/a.bin" ] && echo r="${GT_BE98_RELEASE}" > "$BUILD_DIR/c"\n' > "$O/check"; chmod 755 "$O/check"
printf '#!/bin/sh\n[ -e "$TARGET_DIR/opt/x/a.bin" ] && echo done >> "$TARGET_DIR/opt/x/a.bin"\n' > "$O/finish"; chmod 755 "$O/finish"
yes_ "check and finish run"; [ "$(cat "$BD/c")" = r= ] && [ "$(tail -n 1 "$TD/opt/x/a.bin")" = done ] && ok "check before the files, finish after them, with the environment" || ko "order or environment wrong"
new; printf '#!/bin/sh\nexit 3\n' > "$O/check"; chmod 755 "$O/check"; no_ "a failing check stops the build" 'its own check refused'
[ ! -e "$TD/$M" ] && [ ! -e "$TD/opt" ] && ok "and nothing was added" || ko "added although the check failed"
new; printf '#!/bin/sh\nexit 0\n' > "$O/check"; no_ "a check that is not executable: refused" 'not executable'
new; printf '#!/bin/sh\nexit 3\n' > "$O/finish"; chmod 755 "$O/finish"; no_ "a failing finish stops the build" 'its own last step'
[ -e "$TD/$M" ] && ok "and the marker is there" || ko "files without a marker"
# 6. RELEASE=1: refused here, in build.sh, in post-image.sh and by release-check.sh
new; no_ "release: the key is refused" 'must be empty in a release' y
[ ! -e "$TD/$M" ] && [ ! -e "$TD/opt" ] && ok "release: nothing was added" || ko "release: files added"
new; run ""; : > "$W/conf"; no_ "release: a target that held an overlay is refused" 'carries /etc/gt-be98-private-overlay' y
new; : > "$W/conf"; ln -s /nonexistent "$TD/$M"; no_ "release: a dangling marker counts" 'carries /etc/gt-be98-private-overlay' y
bs() {	# RELEASE value, further configuration lines: build.sh --print-config
	new; { echo "BR2_SRC=/nonexistent"; echo "OUT=$W/out-dir"; echo "WEBUI_DIR="; } > "$W/conf"; [ -z "$2" ] || echo "$2" >> "$W/conf"
	[ -z "$3" ] || { mkdir -p "$W/out-dir/target/etc"; echo m > "$W/out-dir/target/$M"; }
	RELEASE=$1 GT_BE98_LOCAL_CONF=$W/conf sh "$BS" --print-config > "$W/out" 2>&1
}
bs 1 "PRIVATE_OVERLAY=/x" "" && ko "build.sh: release accepted the key" || { grep -q 'must be empty: PRIVATE_OVERLAY' "$W/out" && ok "build.sh: release refuses the key" || ko "build.sh: $(cat "$W/out")"; }
bs 0 "PRIVATE_OVERLAY=/x" "" && ok "build.sh: a lab build takes the key" || ko "build.sh: lab refused: $(cat "$W/out")"
case "$T" in /home/*) ;; *)
	bs 1 "" "" && ok "build.sh: a release without the key passes" || ko "build.sh: $(cat "$W/out")"
	bs 1 "" m && ko "build.sh: release accepted a used output directory" || { grep -q 'was built with a private overlay' "$W/out" && ok "build.sh: release refuses a used output directory" || ko "build.sh: $(cat "$W/out")"; } ;;
esac
# post-image.sh needs a build around it: its own lines are taken out and run
sed -n '/^PRIVATE=no$/,/carries a private overlay/p' "$PI" > "$T/pi.sh"
pi() { TARGET_DIR=$TD RELEASE_MODE=$1 sh -c 'die() { echo "$*"; exit 1; }; set -eu; . "$0"; echo "P=$PRIVATE"' "$T/pi.sh"; }
new; [ "$(pi yes)" = P=no ] && ok "post-image.sh: a release without the marker passes" || ko "post-image.sh: $(pi yes)"
echo m > "$TD/$M"; pi yes > "$W/out" && ko "post-image.sh: release accepted the marker" || { grep -q 'carries a private overlay' "$W/out" && ok "post-image.sh: release refuses the marker" || ko "post-image.sh: $(cat "$W/out")"; }
[ "$(pi no)" = P=yes ] && grep -q '^	\[ "$PRIVATE" = no \] || echo "private overlay: yes' "$PI" && ok "post-image.sh: a lab image says it in ml-bootfs.info" || ko "post-image.sh: no line for ml-bootfs.info"
new; echo 'release-mode yes' > "$TD/etc/gt-be98-release"; sh "$RC" "$TD" > "$W/out" 2>&1 && ok "release-check: a clean tree passes" || ko "release-check: $(grep FAIL "$W/out")"
echo m > "$TD/$M"; sh "$RC" "$TD" > "$W/out" 2>&1; [ "$(grep -c '^FAIL PRIVATE ' "$W/out")$(grep -c '^FAIL' "$W/out")" = 11 ] && ok "release-check: the marker fails it" || ko "release-check: $(cat "$W/out")"
# 7. the recipe runs it last, after the release file, with the release switch
awk '/^define GT_BE98_OS_FINALIZE/ { f = 1 } f && /> \$\(TARGET_DIR\)\/etc\/gt-be98-release/ { r = NR } f && /apply-private-overlay\.sh/ { a = NR } f && /GT_BE98_RELEASE="\$\(BR2_PACKAGE_GT_BE98_OS_RELEASE\)"/ { v = NR } /^endef/ { if (f) exit } END { exit !(r && a > r && v > r && v < a) }' "$MK" &&
	ok "gt-be98-os.mk: last step, after the release file, release switch passed" || ko "gt-be98-os.mk: step missing or in the wrong place"

echo "private overlay test: $pass passed, $fail failed"
[ $fail = 0 ]
