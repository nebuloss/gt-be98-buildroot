#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# stock-keeper.sh: runs ON THE STOCK FIRMWARE, in RAM, for the length of ONE
# stock visit of a slot-1 flash. It is the only writer of slot 1 and of the
# committed slot, and it ends the visit by itself when the flashing host is
# gone. Stock starts nothing of ours after a boot, so every visit starts it
# anew and it lives until the next reset. Slot 2 is never written, no nvram
# is set, nothing is put on /jffs.
#
#   stock-keeper.sh start     cut loose from the caller (guard + keeper)
#   stock-keeper.sh status    one line for the host
#   stock-keeper.sh order W   write | trial | undo; refused once it leads
#                             (but undo in the state STUCK: try again)
#
# $K/plan (written before "start"):
#   MODE    flash    wait for orders: write (new image), trial (boot it once)
#           commit   slot 1 holds the new image, shown healthy: commit it
#           restore  end on the old image, whatever slot 1 holds
#   OLD_R OLD_I OLD_S NEW_R NEW_I NEW_S   sha256 of rootfs and FIT, rootfs size
#   HEALTHY=yes   needed by MODE=commit
#   WROTE=yes     a write of slot 1 was ordered in an earlier visit
# $K/old $K/new   the images and the kit (stock-slot1-flash.sh, ubi tools),
#   each checked against $K/old.sums $K/new.sums ("sha256 name") before use.
# $K/beat         changed by the host every few seconds.
#
# It LEADS (file "taken", never taken back) when the beat stands still for
# SIL s, no next order comes for CAP s, an order cannot be carried out, or the
# host says undo; in the modes commit and restore from the start. Then:
#   slot 1 holds the old image, byte for byte   -> commit it, reboot
#   it does not                                 -> write it back, read back,
#                                                  commit, reboot
#   that failed three times                     -> stay on stock (slot 2
#                                                  committed), state STUCK
# An image is committed only right after both volumes were read and matched.
set -u
export LC_ALL=C
K=${SSK_DIR:-/tmp/ssk}
DEV=${SSK_DEV:-/dev}
SIL=180 CAP=1200 WMAX=900
MODE= OLD_R= OLD_I= OLD_S= NEW_R= NEW_I= NEW_S= HEALTHY= WROTE=
up() { if [ -n "${SSK_NOW:-}" ]; then $SSK_NOW; else local a; read -r a _ < /proc/uptime; echo "${a%%.*}"; fi; }
nap() { ${SSK_SLEEP:-sleep} "$1"; }
say() { echo "$(up) $*" >> "$K/log"; }
put() { echo "$2" > "$K/$1.t" && mv "$K/$1.t" "$K/$1"; }
state() { put state "$*"; say "STATE $*"; }
beat0= beat_t=
tick() {	# a sign of life, and a look at the host's: also while a write runs
	local t b; t=$(up); put tick "$t"
	b=$(get beat); [ -n "$beat_t" ] && [ "$b" = "$beat0" ] || { beat0=$b; beat_t=$t; }
}
get() { local v=; [ -r "$K/$1" ] && read -r v < "$K/$1"; echo "$v"; }
alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null && grep -q stock-keeper "/proc/$1/cmdline" 2>/dev/null; }

committed() { bcm_bootstate 2>/dev/null | grep -oiE 'committed[ :=]*[0-9]' | grep -oE '[0-9]$' | head -n 1; }
slot2_committed() {	# a stock visit runs with slot 2 committed; 0 = it is so
	[ "$(committed)" = 2 ] && return 0
	bcm_bootstate +2 > /dev/null 2>&1; say "slot 2 was not the committed slot: set, now '$(committed)'"
	[ "$(committed)" = 2 ]
}
sums_of() { case $1 in old) want_r=$OLD_R want_i=$OLD_I want_s=$OLD_S;; new) want_r=$NEW_R want_i=$NEW_I want_s=$NEW_S;; esac; }
holds() {	# holds old|new: slot 1 is that image, byte for byte
	local r i; sums_of "$1"; tick
	[ "${#want_r}" = 64 ] && [ "${#want_i}" = 64 ] && [ -n "$want_s" ] || return 1
	r=$(head -c "$want_s" "$DEV/ubi0_4" 2>/dev/null | sha256sum | cut -d' ' -f1); tick
	i=$(sha256sum "$DEV/ubi0_3" 2>/dev/null | cut -d' ' -f1); tick
	say "slot 1 against $1: rootfs $([ "$r" = "$want_r" ] && echo same || echo DIFFERENT), FIT $([ "$i" = "$want_i" ] && echo same || echo DIFFERENT)"
	[ "$r" = "$want_r" ] && [ "$i" = "$want_i" ]
}
have() {	# have old|new: all six files are here and right
	local w n g c=0
	[ -r "$K/$1.sums" ] || return 1
	while read -r w n; do
		tick; g=$(sha256sum "$K/$1/$n" 2>/dev/null | cut -d' ' -f1); [ "$g" = "$w" ] || return 1; c=$((c + 1))
	done < "$K/$1.sums"
	[ $c = 6 ]
}
writers() {	# a write started by a keeper that died goes on: 0 = one runs
	local p; for p in $(pidof ubiupdatevol ubirsvol 2>/dev/null) $(get writer); do kill -0 "$p" 2>/dev/null && return 0; done; return 1
}
write() {	# write old|new with the kit, then read both volumes back
	local t0
	sums_of "$1"; have "$1" || { say "the files of the $1 image are not here, or not right"; return 1; }
	put wrote "$1"; rm -f "$K/rc"; t0=$(up); tick
	( cd "$K/$1" && sh ./stock-slot1-flash.sh rootfs.squashfs "$want_r" ml-bootfs.itb "$want_i" > "$K/flash-$1.log" 2>&1 < /dev/null; put rc $? ) &
	put writer $!
	while [ ! -s "$K/rc" ]; do
		nap 2; tick
		[ $(($(up) - t0)) -lt $WMAX ] || { say "the write did not end in $WMAX s"; kill "$(get writer)" $(pidof ubiupdatevol ubirsvol 2>/dev/null) 2>/dev/null; break; }
	done
	rm -f "$K/writer"; say "write of $1 ended with $(get rc): $(tail -n 1 "$K/flash-$1.log" 2>/dev/null)"
	holds "$1"
}
leave() {	# the reboot; it must come
	local n=0
	while [ $n -lt 3 ]; do n=$((n + 1)); sync; say "reboot $n"; reboot; nap 120; tick; done
	state STUCK the reboot does not come; stay
}
once() {	# boot slot 1 once; it stays uncommitted
	slot2_committed || say "slot 2 is not committed: a plain reboot boots slot 1"
	local v
	if [ "$(committed)" != 1 ]; then
		v=$(devmem 0xff802628 32 2>/dev/null) && devmem 0xff802628 32 "0x00$(printf %06X $((v & 0xFFFFFF)))" 2>/dev/null
		bcm_bootstate 3 > /dev/null 2>&1
	fi
	state "LEAVING once $1"; leave
}
commit() {	# commit old|new. Stock's init rewrites the boot state just after start_service_ready=1: not before
	local n=0
	holds "$1" || return 1
	state "COMMITTING $1"
	while [ "$(nvram get start_service_ready 2>/dev/null)" != 1 ]; do
		n=$((n + 1)); [ $n -le 30 ] || { say "stock never said start_service_ready=1: not committed"; once "$1"; }
		nap 10; tick
	done
	nap 10; tick; bcm_bootstate +1 > /dev/null 2>&1
	[ "$(committed)" = 1 ] || { say "committed 1 was not taken: '$(committed)'"; once "$1"; }
	nap 30; tick
	[ "$(committed)" = 1 ] || { say "committed 1 did not hold: '$(committed)'"; once "$1"; }
	state "LEAVING committed $1"; leave
}
stay() {	# on stock, answering; the host or a person may order "undo" to try again
	while :; do
		tick; mv "$K/order" "$K/order.now" 2>/dev/null && [ "$(get order.now)" = undo ] && restore
		nap 5
	done
}
restore() {	# end on the old image; does not return
	local n=0 t0
	commit old
	if [ -z "$(get wrote)" ] && [ "$WROTE" != yes ]; then
		say "nothing was written, and slot 1 is not the old image that was named: booted once, not committed"; once old
	fi
	slot2_committed || say "slot 2 is not the committed slot: going on, slot 1 must become whole"
	state "RESTORING"; t0=$(up)
	until have old; do
		[ $(($(up) - t0)) -lt $CAP ] || { state "STUCK the old image never came"; stay; }
		nap 5; tick
	done
	while [ $n -lt 3 ]; do n=$((n + 1)); say "writing the old image back, try $n"; write old && commit old; done
	state "STUCK the old image could not be written back"; stay
}
lead() { [ -e "$K/taken" ] || put taken "$(up) $*"; say "LEADS: $*"; restore; }
flash() {
	local t to o
	slot2_committed || lead "slot 2 cannot be made the committed slot"
	state ARMED; to=$(up)
	while :; do
		tick; t=$(up)
		[ $((t - beat_t)) -lt "$SIL" ] || lead "no beat of the host for $((t - beat_t)) s"
		[ $((t - to)) -lt "$CAP" ] || lead "no next order for $((t - to)) s"
		o=; mv "$K/order" "$K/order.now" 2>/dev/null && o=$(get order.now)
		case "$o/$(get state)" in
		/*) ;;
		undo/*) lead "ordered";;
		write/ARMED)
			[ "$(committed)" = 2 ] || lead "slot 2 is not the committed slot: nothing written"
			holds old || lead "slot 1 is not the old image that was named: nothing written"
			have old && have new || lead "an image is not here, or not right: nothing written"
			state "WRITING new"; write new || lead "the write of the new image failed"
			state WRITTEN; to=$(up);;
		trial/WRITTEN)
			slot2_committed || lead "slot 2 is not the committed slot: no trial of an image nobody has seen"
			once new;;
		*) say "order '$o' does not fit the state '$(get state)': ignored";;
		esac
		nap 3
	done
}
run() {
	local p n=0; p=$(get pid)
	[ "$p" != $$ ] && alive "$p" && { say "a keeper runs already: $p"; exit 0; }
	put pid $$; tick; echo -1000 > /proc/self/oom_score_adj 2>/dev/null
	. "$K/plan" || exit 1
	say "keeper $$ mode=$MODE taken='$(get taken)' wrote='$(get wrote)' free=$(df -k "$K" 2>/dev/null | tail -n 1 | awk '{print $4}') KB"
	while writers; do n=$((n + 1)); [ $n -le 450 ] || break; tick; nap 2; done
	rm -f "$K/writer"
	case "$(get state)" in LEAVING*) say "the reboot was ordered already: no write into it"; leave;; esac
	case $MODE in
	flash)	[ ! -e "$K/taken" ] || lead "again after a restart"
		[ -z "$(get wrote)" ] || lead "the keeper died after a write began"
		flash;;
	commit)	put taken "$(up) mode commit"
		[ "$HEALTHY" = yes ] || lead "nobody has shown the new image healthy"
		commit new; WROTE=yes; lead "slot 1 does not hold the new image";;
	restore) lead "mode restore";;
	*) say "no mode"; exit 1;;
	esac
}
guard() {	# starts the keeper again when something kills it
	local n=0
	put guard $$; echo -1000 > /proc/self/oom_score_adj 2>/dev/null
	while [ $n -lt 5 ]; do
		sh "$K/stock-keeper.sh" run && exit 0
		n=$((n + 1)); say "the keeper died, start $n"; nap 2
	done
	say "the keeper died five times"
}
case "${1:-}" in
start)	cd "$K" || exit 1
	nohup sh "$K/stock-keeper.sh" guard < /dev/null >> "$K/out" 2>&1 &
	echo KEEPER-STARTED;;
guard) guard;;
run) run;;
status)	[ -r "$K/plan" ] || { echo "KEEPER none"; exit 0; }
	a=dead; alive "$(get pid)" && a=alive
	echo "KEEPER $a age=$(($(up) - $(get tick | grep . || echo 0))) leads=$([ -e "$K/taken" ] && echo yes || echo no) wrote=$(get wrote) state=$(get state)";;
order)	[ ! -e "$K/taken" ] || case "$2$(get state)" in undoSTUCK*) true;; *) false;; esac || { echo "ORDER-REFUSED the keeper leads: $(get taken)"; exit 3; }
	alive "$(get pid)" || { echo "ORDER-REFUSED no keeper runs"; exit 4; }
	put order "$2"; echo "ORDER-LEFT $2";;
*) sed -n '4,14p' "$0"; exit 2;;
esac
