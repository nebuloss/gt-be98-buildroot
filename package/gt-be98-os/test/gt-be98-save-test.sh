#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Settings over a restart: sbin/gt-be98-save, sbin/gt-be98-autosave and the
# restore of init.d/gt-be98-jffs on a scratch tree: a save, a restart (a fresh
# image tree + apply_state), power cuts in the middle of a save, a file that
# changes meanwhile, a full /jffs.   sh test/gt-be98-save-test.sh   (no root)
set -u
SRC=$(cd "$(dirname "$0")/../src" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "ok   $1"; }
ko() { echo "FAIL $1"; fail=$((fail + 1)); }
is() { [ "$2" = "$3" ] && ok "$1" || ko "$1: got [$2], want [$3]"; }

export GT_BE98_ROOT="$T/root" GT_BE98_JFFS="$T/jffs" GT_BE98_MOUNTS="$T/mounts" GT_BE98_RUN="$T" \
	GT_BE98_JFFS_CONF="$T/conf" GT_BE98_JFFS_ST="$T/status"
{ cat "$SRC/conf.d/gt-be98-jffs"; echo 'AUTOSAVE_INTERVAL=0.2'; } > "$T/conf"
echo 'ubi0:jffs2 /jffs ubifs rw,relatime 0 0' > "$T/mounts"
mkdir -p "$T/bin" "$T/jffs"
printf '#!/bin/sh\necho "$*" >> "%s/log"\n' "$T" > "$T/bin/logger"
printf '#!/bin/sh\nexec sh "%s/sbin/gt-be98-save" "$@"\n' "$SRC" > "$T/bin/gt-be98-save"
chmod +x "$T/bin"/*
PATH="$T/bin:$PATH"; export PATH
J=$T/jffs/mainline-os R=$T/root
save() { gt-be98-save --local "$@" 2>/dev/null; }
put() { mkdir -p "$(dirname "$R/$1")"; echo "$2" > "$R/$1"; }
# a restart: the root is the image's again, then the service's restore
restart() {
	rm -rf "$R" "$T/status"
	put etc/conf.d/gt-be98-lan "image default"
	put etc/hostname image
	( einfo() { :; }; ewarn() { echo "warn $*"; }; eerror() { echo "err $*"; }
	. "$T/conf"; . "$SRC/init.d/gt-be98-jffs"; apply_state; status_set rw test ) > "$T/said"
	STATE=$(sed -n 's/^state=//p' "$T/status")
}

# 1. every file the web UI (or a tool it runs) writes as a setting
WEBUI_FILES="etc/webui/webui.db etc/webui/ssh/authorized_keys root/.ssh/authorized_keys
etc/hostapd/networks.conf etc/hostapd/wifi-slots etc/conf.d/gt-be98-wifi-ap etc/conf.d/gt-be98-wifi-accel
etc/conf.d/gt-be98-macaddr etc/conf.d/gt-be98-lan etc/gt-be98-wan/wan.conf etc/gt-be98-router/router.conf
etc/gt-be98-networks.conf etc/gt-be98-dhcp-hosts.conf etc/gt-be98-addresses.conf etc/gt-be98-services.conf"
restart
for f in $WEBUI_FILES; do put "$f" "set $f"; done
mkdir -p "$R/etc/runlevels/default" "$R/etc/init.d"
put etc/init.d/gt-be98-wifi service
ln -s /etc/init.d/gt-be98-wifi "$R/etc/runlevels/default/gt-be98-wifi"
put etc/hostname changed
save; is "a save" $? 0
restart
for f in $WEBUI_FILES; do is "kept: $f" "$(cat "$R/$f" 2>/dev/null)" "set $f"; done
[ -L "$R/etc/runlevels/default/gt-be98-wifi" ] && ok "kept: Wi-Fi on (its runlevel link)" || ko "runlevel link lost"
is "not a setting: the image's" "$(cat "$R/etc/hostname")" image
is "status: the state was read" "$STATE" ok

# 1b. SSH keys: the image's are never saved; those an older image left in the save
KT='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA'
key() { echo "${KT}$(printf '%s' "$1$1$1$1$1$1$1$1$1$1$1$1$1$1$1$1$1$1$1$1$1$1" | cut -c1-42) $1"; }
IK=etc/ssh/authorized_keys/root UK=root/.ssh/authorized_keys WK=root/.ssh/authorized_keys.withdrawn
keys() { sed 's/.* //' "$R/$1" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }	# their comments
# oldsave IMAGE-KEYS USER-KEYS: the save an older image made (it kept the image's file)
oldsave() {
	rm -rf "$R" "$J" "$T/log"; : > "$T/log"; put etc/webui/webui.db x
	mkdir -p "$R/root/.ssh" "$R/etc/ssh/authorized_keys"
	for k in $1; do key "$k"; done > "$R/$IK"; for k in $2; do key "$k"; done > "$R/$UK"
	{ sed 's/^ALLOW_PATHS="/&etc\/ssh\/authorized_keys /' "$T/conf"; } > "$T/oldconf"
	GT_BE98_JFFS_CONF="$T/oldconf" gt-be98-save --local 2>/dev/null
	tar -tzf "$J/state.tgz" | grep -q "^$IK" || ko "the test's old save has no image key"
}
# a start of an image with keys $1: its file is there before the restore
bootwith() {
	rm -rf "$R" "$T/status"; mkdir -p "$R/etc/ssh/authorized_keys"
	[ -z "$1" ] || for k in $1; do key "$k"; done > "$R/$IK"
	( einfo() { :; }; ewarn() { echo "warn $*"; }; eerror() { echo "err $*"; }
	. "$T/conf"; . "$SRC/init.d/gt-be98-jffs"; apply_state ) > "$T/said"
}
oldsave "lab old" "mine"; bootwith "lab new"
is "SSH: the new image's keys are used, not the saved ones of the old image" "$(keys $IK)" "lab new"
is "  the user's stay, the key the image no longer has is put aside" "$(keys $UK)/$(keys $WK)" "mine/old"
is "  named in the log and on the console, once" "$(grep -c 'no longer accepted, kept in' "$T/log") $(grep -c 'no longer accepted' "$T/said")" "1 1"
grep -q "SSH key .*SHA256:.*old .*no longer accepted" "$T/log" && ok "  with its fingerprint" || { command -v ssh-keygen > /dev/null && ko "  no fingerprint: $(cat "$T/log")" || ok "  (no ssh-keygen here)"; }
is "  private" "$(stat -c %a "$R/$WK" "$R/root/.ssh" | tr '\n' ' ')" "600 700 "
bootwith "lab new"; is "  the same save at the next start: the same" "$(keys $IK)/$(keys $UK)/$(keys $WK)" "lab new/mine/old"
save; bootwith "lab new"
is "  after a save by this image: kept aside, the image's file is not in the save" "$(keys $WK) $(tar -tzf "$J/state.tgz" | grep -c "$IK") $(cat "$T/said")" "old 0 "
oldsave "lab" "mine"; bootwith "lab"
is "SSH: the same key in both images: nothing to put aside" "$(keys $IK)/$(keys $UK)/$(keys $WK)" "lab/mine/"
oldsave "lab old" ""; bootwith ""
is "SSH: an image without keys and no key of the user: the old ones stay valid, as the user's" "$(keys $IK)/$(keys $UK)/$(keys $WK)" "/lab old/"
is "  said" "$(grep -c 'kept as one of yours' "$T/log")" 2
oldsave "lab" "mine"; bootwith ""
is "SSH: an image without keys, the user has one: the image's old one is put aside" "$(keys $UK)/$(keys $WK)" "mine/lab"
oldsave "lab" ""; put etc/webui/ssh/authorized_keys "$(key web)"; GT_BE98_JFFS_CONF="$T/oldconf" gt-be98-save --local 2>/dev/null; bootwith ""
is "  the web UI's list counts as the user's" "$(keys $UK)/$(keys $WK)" "/lab"
rm -rf "$R" "$J"; restart; for f in $WEBUI_FILES; do put "$f" "set $f"; done; ln -s /etc/init.d/gt-be98-wifi "$R/etc/runlevels/default/gt-be98-wifi" 2>/dev/null || { mkdir -p "$R/etc/runlevels/default"; ln -s /etc/init.d/gt-be98-wifi "$R/etc/runlevels/default/gt-be98-wifi"; }; save

# 2. each of them alone is a change that is saved; what was removed stays removed
for f in $WEBUI_FILES; do
	a=$(gt-be98-save --digest); put "$f" "new $f"
	[ "$(gt-be98-save --digest)" != "$a" ] || ko "a change of $f alone is not seen"
done
a=$(gt-be98-save --digest); rm "$R/etc/runlevels/default/gt-be98-wifi"
[ "$(gt-be98-save --digest)" != "$a" ] && ok "Wi-Fi switched off alone is seen" || ko "a removed runlevel link is not seen"
rm "$R/etc/gt-be98-addresses.conf"
a=$(gt-be98-save --digest); put var/lib/chrony/drift 1
is "chrony's drift alone saves nothing" "$(gt-be98-save --digest)" "$a"
save --if-changed; restart
[ ! -e "$R/etc/gt-be98-addresses.conf" ] && [ ! -L "$R/etc/runlevels/default/gt-be98-wifi" ] && ok "removed stays removed" || ko "a removed setting came back"
put etc/hostapd/networks.conf once; save; a=$(ls -i "$J/state.tgz" | cut -d' ' -f1)
put etc/hostapd/networks.conf twice; save
is "one save writes one archive: the previous one is only renamed" "$(ls -i "$J/state.tgz.prev" | cut -d' ' -f1) $(tar -xzOf "$J/state.tgz.prev" etc/hostapd/networks.conf)" "$a once"
is "and nothing else is left" "$(ls "$J" | tr '\n' ' ')" "state.digest state.tgz state.tgz.prev state.tgz.sha256 "
is "nothing changed: nothing written" "$(ls -i "$J/state.tgz"; save --if-changed)" "$(ls -i "$J/state.tgz")"
c=$(stat -c %z "$J"); sleep 0.1; save --if-changed
is "nothing changed: not even the directory's inode (every write of it reaches the flash)" "$(stat -c %z "$J")" "$c"
chmod 755 "$J"; save --if-changed; is "a directory others could read is closed again" "$(stat -c %a "$J")" 700

# 3. power cuts: the last save is damaged, or its sum is the old one's
put etc/hostapd/networks.conf first; save
put etc/hostapd/networks.conf second; save
cp -a "$J" "$T/good"
again() { rm -rf "$J"; cp -a "$T/good" "$J"; }
echo "0000  state.tgz" > "$J/state.tgz.sha256"; restart
is "whole archive, old sum: applied" "$(cat "$R/etc/hostapd/networks.conf") $STATE" "second ok"
for cut in 0 1 200; do
	again; head -c $cut "$T/good/state.tgz" > "$J/state.tgz"; restart
	is "archive cut at $cut bytes: the save before it" "$(cat "$R/etc/hostapd/networks.conf") $STATE" "first prev"
done
grep -q 'daemon.crit.*damaged' "$T/log" && ok "said in the log" || ko "not said"
put etc/hostapd/networks.conf third; save; restart
is "the next save works" "$(cat "$R/etc/hostapd/networks.conf") $STATE" "third ok"
tar -xzOf "$J/state.tgz.prev" etc/hostapd/networks.conf 2>/dev/null | grep -qx first && ok "a damaged archive never replaces the good previous one" || ko "previous overwritten"
again; rm "$J/state.tgz"; restart
is "cut between the two names: the save before it" "$(cat "$R/etc/hostapd/networks.conf") $STATE" "first prev"
again; rm "$J/state.tgz.prev"; restart
is "cut before the previous one has its name again: the last save" "$(cat "$R/etc/hostapd/networks.conf") $STATE" "second ok"
again; rm "$J/state.tgz.prev"; ln "$J/state.tgz" "$J/state.tgz.prev"; cp "$J/state.tgz" "$J/state.tgz.new"; restart
is "cut with both names on one archive: the last save" "$(cat "$R/etc/hostapd/networks.conf") $STATE" "second ok"
put etc/hostapd/networks.conf third; save; restart
is "and the next save works" "$(cat "$R/etc/hostapd/networks.conf") $STATE $(tar -xzOf "$J/state.tgz.prev" etc/hostapd/networks.conf)" "third ok second"
again; echo x > "$J/state.tgz"; echo x > "$J/state.tgz.prev"; restart
is "both damaged: the image's, and said" "$(cat "$R/etc/conf.d/gt-be98-lan") $STATE" "image default lost"
save; save; is "the damaged one is kept beside the new save" "$(cat "$J/state.tgz.damaged")" x
echo y > "$J/state.tgz"; save; is "the first one, not each" "$(cat "$J/state.tgz.damaged")" x
rm -rf "$J"; restart
is "never saved: no word of damage" "$STATE $(cat "$T/said")" "none "

# 4. a file that changes while the archive is written; a full /jffs
again; restart
REALTAR=$(command -v tar)
cat > "$T/bin/tar" <<EOF2
#!/bin/sh
case "\$1:\$2" in
-czf:*.new) [ ! -e "$T/full" ] || { echo part > "\$2"; exit 2; }	# GNU tar's code for a write error
	"$REALTAR" "\$@"; rc=\$?
	[ -e "$T/written" ] || { echo "after the archive" > "$R/etc/webui/webui.db"; touch "$T/written"; }
	exit \$rc ;;
esac
exec "$REALTAR" "\$@"
EOF2
chmod +x "$T/bin/tar"
put etc/webui/webui.db "before"; save; restart
is "the database written meanwhile is in the save" "$(cat "$R/etc/webui/webui.db")" "after the archive"
touch "$T/full"; a=$(sha256sum < "$J/state.tgz"); put etc/webui/webui.db more
save; is "/jffs full: an error" $? 1
is "/jffs full: the last save untouched" "$(sha256sum < "$J/state.tgz") $(ls "$J" | grep -c new)" "$a 0"
rm "$T/full" "$T/bin/tar"
tar -czf /dev/full "$SRC" 2>/dev/null; is "tar's code for a full disk" $? 2
# written WHILE tar reads it: tar ends with 1 and the archive may hold half a file
cat > "$T/bin/tar" <<EOF2
#!/bin/sh
case "\$1:\$2" in
-czf:*.new) if [ -s "$T/during" ]; then
		sed -i 1d "$T/during"
		echo half > "$R/etc/webui/webui.db"; "$REALTAR" "\$@"; echo "whole" > "$R/etc/webui/webui.db"; exit 1
	fi ;;
esac
exec "$REALTAR" "\$@"
EOF2
chmod +x "$T/bin/tar"
put etc/webui/webui.db more; echo 1 > "$T/during"
save; is "a file changed while it was read: once more, no error" $? 0
restart; is "and never the half of it" "$(cat "$R/etc/webui/webui.db")" whole
a=$(sha256sum < "$J/state.tgz"); seq 9 > "$T/during"; put etc/webui/webui.db more
gt-be98-save --local 2> "$T/err"; is "it changes at every try: an error" $? 1
grep -q 'kept changing' "$T/err" && ! grep -q full "$T/err" && ok "with the right reason" || ko "reason: $(cat "$T/err")"
is "the last save untouched" "$(sha256sum < "$J/state.tgz") $(ls "$J" | grep -c new)" "$a 0"
rm "$T/bin/tar" "$T/during"
# the same with the real tar: a file that grows without a pause
head -c 3000000 /dev/urandom > "$R/etc/webui/webui.db"
( while :; do echo x; done >> "$R/etc/webui/webui.db" ) & W=$!
gt-be98-save --local 2> "$T/err"; rc=$?; kill $W; wait $W 2>/dev/null
is "real tar, a file that grows without a pause: refused" "$rc $(grep -c 'kept changing' "$T/err")" "1 1"
put etc/webui/webui.db quiet; save; restart
is "and saved once it rests" "$(cat "$R/etc/webui/webui.db") $STATE" "quiet ok"

# 5. the autosave: also when the database never rests; nothing on a read-only /jffs
save; put etc/hostapd/networks.conf by-autosave
( while sleep 0.05; do date +%N > "$R/etc/webui/webui.db"; done ) & W=$!
sh "$SRC/sbin/gt-be98-autosave" & A=$!
n=0; while [ $n -lt 100 ] && ! tar -xzOf "$J/state.tgz" etc/hostapd/networks.conf 2>/dev/null | grep -qx by-autosave; do sleep 0.2; n=$((n + 1)); done
[ $n -lt 100 ] && ok "autosave: saved although the database keeps changing" || ko "autosave never saved"
kill $A $W; wait 2>/dev/null
# the web UI saves the stream itself: the autosave adds nothing
printf '#!/bin/sh\n[ "$1" = --digest ] || echo . >> "%s/autosaves"\nexec sh "%s/sbin/gt-be98-save" "$@"\n' "$T" "$SRC" > "$T/bin/gt-be98-save"
sed 's/^AUTOSAVE_INTERVAL=0.2/AUTOSAVE_INTERVAL=1.5/' "$T/conf" > "$T/conf1"	# on the box: 300 s, the web UI's 60 s
( while :; do sh "$SRC/sbin/gt-be98-save" --local --if-changed 2>/dev/null; date +%N > "$R/etc/webui/webui.db"; sleep 0.5; done ) & W=$!
GT_BE98_JFFS_CONF="$T/conf1" sh "$SRC/sbin/gt-be98-autosave" & A=$!
sleep 6.5; kill $A $W; wait 2>/dev/null
[ ! -e "$T/autosaves" ] && ok "autosave: nothing twice while the web UI saves" || ko "autosave wrote $(wc -l < "$T/autosaves") times beside the web UI"
echo 'ubi0:jffs2 /jffs ubifs ro,relatime 0 0' > "$T/mounts"
save; is "/jffs read-only: an error" $? 1
[ $fail = 0 ] && echo "all passed" || { echo "$fail FAILED"; exit 1; }
