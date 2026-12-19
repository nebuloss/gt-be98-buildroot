#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Host test of package/gt-be98-os/apply-local-conf.sh, release mode against
# lab mode, on a fake target tree (no Buildroot, no root):
#   sh package/gt-be98-os/test/apply-local-conf-release-test.sh
# Every release refusal has a lab twin that must still be accepted, and the
# release result is checked with board/gt-be98-mainline/release-check.sh.
set -u
here=$(cd "$(dirname "$0")" && pwd)
# [MAC-ALLOC] the generator (or a copy of it) finds its allocator here
export GT_BE98_MACALLOC="$here/../src/sbin/gt-be98-macalloc"
A=$here/../apply-local-conf.sh
RC=$here/../../../board/gt-be98-mainline/release-check.sh
T=$(mktemp -d)
trap 'rm -rf "${T:?}"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); echo "ok   $*"; }
ko() { fail=$((fail + 1)); echo "FAIL $*"; }

# lab material, generated here (test values only)
mkdir -p "$T/hk"
for t in ed25519 ecdsa rsa; do
	printf '%s\n' '-----BEGIN OPENSSH PRIVATE KEY-----' test '-----END OPENSSH PRIVATE KEY-----' > "$T/hk/ssh_host_${t}_key"
	echo "ssh-$t AAAAtesthostkey$t root@testhost" > "$T/hk/ssh_host_${t}_key.pub"
done
echo 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItestrecipientkey tester@testlaptop' > "$T/ak"

target() {	# fresh fake target dir in $TD
	TD=$T/target
	rm -rf "$TD"
	mkdir -p "$TD/etc/ssh" "$TD/etc/conf.d" "$TD/etc/runlevels/default" "$TD/etc/syslog.d" "$TD/usr/sbin" "$TD/etc/webui"
	echo 'root:x:0:0::/root:/bin/sh' > "$TD/etc/passwd"
	echo 'root::19000:0:99999:7:::' > "$TD/etc/shadow"
	echo 'hostname' > "$TD/etc/dhcpcd.conf"
	printf 'NETCONSOLE="@/rnr0,6666@192.0.2.5/"\nNETCONSOLE_WAIT=30\n' > "$TD/etc/conf.d/gt-be98-netconsole"
	printf '#!/bin/sh\n# webui build with the setup-token feature\n' > "$TD/usr/sbin/webui"
	chmod +x "$TD/usr/sbin/webui"
	echo 'release-mode yes' > "$TD/etc/gt-be98-release"
	BOARD=	# [BOARD-GATE] gt-be98-os.mk's GT_BE98_BOARD (rtb: RT-BE86U)
}
conf() {	# KEY=VALUE... -> $T/conf
	: > "$T/conf"
	for kv in "$@"; do echo "$kv" >> "$T/conf"; done
}
run() {	# release(y|"") -> rc
	GT_BE98_LOCAL_CONF=$T/conf TARGET_DIR=$TD HOST_DIR=/nonexistent GT_BE98_RELEASE=$1 \
		GT_BE98_BOARD=$BOARD sh "$A" > "$T/out" 2>&1
}

# 1. each lab key: refused in release, accepted in lab mode
for kv in "SSH_HOSTKEY_DIR=$T/hk" "WEBUI_PASSWORD=secret123" \
	"WEBUI_PASSWORD_HASH=ab:0123456789012345678901234567890123456789012345678901234567890abc" \
	"SYSLOG_REMOTE=192.0.2.9" "NETCONSOLE=@/rnr0,6666@192.0.2.9/" \
	"RNR0_FALLBACK=192.0.2.10/24" "USB_FALLBACK=192.0.2.11/24"; do
	k=${kv%%=*}
	target; conf "SSH_AUTHORIZED_KEYS=$T/ak" "$kv"
	if run y; then ko "release accepted $k"; else
		grep -q "must be empty in a release image: $k" "$T/out" && ok "release refuses $k" || ko "release refused $k without naming it: $(cat "$T/out")"
	fi
	target; conf "SSH_AUTHORIZED_KEYS=$T/ak" "$kv"
	run "" && ok "lab mode accepts $k" || ko "lab mode refused $k: $(cat "$T/out")"
done

# 2. lab build: host keys and the hash are baked in (the reason for release mode)
target; conf "SSH_AUTHORIZED_KEYS=$T/ak" "SSH_HOSTKEY_DIR=$T/hk" "WEBUI_PASSWORD=secret123"
run ""
[ -f "$TD/etc/ssh/ssh_host_ed25519_key" ] && ok "lab: host keys installed" || ko "lab: no host keys"
[ -f "$TD/etc/webui/auth.conf" ] && ok "lab: auth.conf written" || ko "lab: no auth.conf"
grep -q 'tester@testlaptop' "$TD/etc/ssh/authorized_keys/root" && ok "lab: key comment kept" || ko "lab: key comment dropped"

# 3. release build, clean configuration, over a target that held lab files
target
cp "$T/hk/ssh_host_rsa_key" "$TD/etc/ssh/"
echo 'HASH=0123456789012345678901234567890123456789012345678901234567890abc' > "$TD/etc/webui/auth.conf"
printf '*.*\t@192.0.2.9\n' > "$TD/etc/syslog.d/60-remote.conf"
conf "SSH_AUTHORIZED_KEYS=$T/ak"
if run y; then ok "release: clean configuration accepted"; else ko "release refused a clean configuration: $(cat "$T/out")"; fi
ls "$TD"/etc/ssh/ssh_host_* >/dev/null 2>&1 && ko "release: host keys left in the target" || ok "release: no host keys"
[ -e "$TD/etc/webui/auth.conf" ] && ko "release: auth.conf left" || ok "release: no auth.conf"
[ -e "$TD/etc/syslog.d/60-remote.conf" ] && ko "release: remote syslog left" || ok "release: no remote syslog"
grep -q '^NETCONSOLE=$' "$TD/etc/conf.d/gt-be98-netconsole" && ok "release: NETCONSOLE of an earlier build reset" || ko "release: NETCONSOLE kept: $(grep ^NETCONSOLE= "$TD/etc/conf.d/gt-be98-netconsole")"
[ "$(cat "$TD/etc/ssh/authorized_keys/root")" = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItestrecipientkey' ] &&
	ok "release: authorized key without its comment" || ko "release: authorized_keys = $(cat "$TD/etc/ssh/authorized_keys/root")"
[ -L "$TD/etc/runlevels/default/webui" ] && [ -L "$TD/etc/runlevels/default/gt-be98-webui-guard" ] &&
	ok "release: webui + guard enabled without a password" || ko "release: webui not enabled"
grep -q 'first login: setup token' "$T/out" && ok "release: says how the first login works" || ko "release: no first-login line"
grep -q 'no setup token' "$T/out" && ko "release: warned about a webui that has the token" || ok "release: no false warning about the webui"
# a webui without the token feature: still enabled (the guard refuses it at
# boot), but the build says so
target; printf '#!/bin/sh\n' > "$TD/usr/sbin/webui"; conf "SSH_AUTHORIZED_KEYS=$T/ak"; run y
grep -q 'no first-login setup token' "$T/out" && ok "release: warns about a webui without the token" || ko "release: no warning for an old webui"

# 3b. WEBUI-LAB-TOKEN: a lab image without a password starts the webui with the
# setup token, like a release; a lab webui without the token stays disabled
target; conf "SSH_AUTHORIZED_KEYS=$T/ak"; run ""
[ -L "$TD/etc/runlevels/default/webui" ] && [ -L "$TD/etc/runlevels/default/gt-be98-webui-guard" ] && [ ! -e "$TD/etc/webui/auth.conf" ] &&
	ok "WEBUI-LAB-TOKEN: lab, no password: webui + guard enabled, no auth.conf" || ko "WEBUI-LAB-TOKEN: lab webui not enabled: $(tail -1 "$T/out")"
grep -q 'first login: setup token' "$T/out" && ok "WEBUI-LAB-TOKEN: lab says how the first login works" || ko "WEBUI-LAB-TOKEN: no first-login line"
target; printf '#!/bin/sh\n' > "$TD/usr/sbin/webui"; conf "SSH_AUTHORIZED_KEYS=$T/ak"; run ""
[ ! -e "$TD/etc/runlevels/default/webui" ] && grep -q 'installed, disabled' "$T/out" &&
	ok "WEBUI-LAB-TOKEN: lab webui without the token stays disabled" || ko "WEBUI-LAB-TOKEN: tokenless lab webui enabled"

# 4. the release target passes release-check; the lab target does not
target; conf "SSH_AUTHORIZED_KEYS=$T/ak"; run y
sh "$RC" -u tester -s testhost "$TD" > "$T/rc.out" 2>&1 && ok "release target passes release-check" || { ko "release target fails release-check"; cat "$T/rc.out"; }
target; conf "SSH_AUTHORIZED_KEYS=$T/ak" "SSH_HOSTKEY_DIR=$T/hk" "WEBUI_PASSWORD=secret123"; run ""
sh "$RC" -u tester -s testhost "$TD" > "$T/rc.out" 2>&1
[ $? = 1 ] && grep -q '^FAIL HOSTKEY' "$T/rc.out" && grep -q '^FAIL PWHASH' "$T/rc.out" &&
	grep -q '^FAIL AKCOMMENT' "$T/rc.out" && ok "lab target fails release-check (HOSTKEY, PWHASH, AKCOMMENT)" ||
	{ ko "lab target not refused by release-check"; cat "$T/rc.out"; }

# 5. the RT-BE86U first-boot client bridge's upstream (BRIDGE_*): checked by
# the image's own generator, refused in a release and on a board without it
B86=$here/../src/board/rt-be86u
G=$here/../src/sbin/gt-be98-wifi-gen
rtb() {	# a target with the RT-BE86U first-boot default and the generator
	target; BOARD=RT-BE86U; mkdir -p "$TD/etc/hostapd"
	cp "$B86/networks.conf" "$TD/etc/hostapd/networks.conf"
	cp "$B86/gt-be98-networks.conf" "$TD/etc/gt-be98-networks.conf"
	cp "$G" "$TD/usr/sbin/gt-be98-wifi-gen"
}
rtb; conf "SSH_AUTHORIZED_KEYS=$T/ak" "BRIDGE_SSID='Up stream'" "BRIDGE_PASSPHRASE='correct horse 1'"
if run ""; then
	[ "$(sed -n '/^station=5gl$/,$p' "$TD/etc/hostapd/networks.conf" | sed -n '2,4p' | tr '\n' '|')" = "ssid=Up stream|security=psk2sae|passphrase=correct horse 1|" ] &&
		ok "lab: BRIDGE_SSID/PASSPHRASE in the station block (psk2sae default)" ||
		ko "lab: station block = $(tr '\n' '|' < "$TD/etc/hostapd/networks.conf")"
	[ "$(stat -c %a "$TD/etc/hostapd/networks.conf")" = 600 ] && ok "lab: the list is 0600" || ko "lab: list mode $(stat -c %a "$TD/etc/hostapd/networks.conf")"
	grep -q 'bridge: upstream set (psk2sae)' "$T/out" && ok "lab: the summary names the bridge" || ko "lab: no bridge summary: $(tail -1 "$T/out")"
else ko "lab: BRIDGE_SSID refused: $(cat "$T/out")"; fi
# [BOARD-GATE] the board comes from gt-be98-os.mk, not the target (its release
# file is written after apply-local-conf: absent on a fresh build)
rtb; rm -f "$TD/etc/gt-be98-release"; conf "SSH_AUTHORIZED_KEYS=$T/ak" "BRIDGE_SSID=Up" "BRIDGE_PASSPHRASE='correct horse 1'"
run "" && ok "lab: fresh RT-BE86U target (no release file yet): the generator accepts" || ko "lab: fresh RT-BE86U target refused: $(cat "$T/out")"
rtb; BOARD=; echo 'board RT-BE86U' >> "$TD/etc/gt-be98-release"; conf "SSH_AUTHORIZED_KEYS=$T/ak" "BRIDGE_SSID=Up" "BRIDGE_PASSPHRASE='correct horse 1'"
run "" && ko "lab: a stale target board line decided the generator" || ok "lab: without GT_BE98_BOARD a stale target board line decides nothing"
rtb; conf "SSH_AUTHORIZED_KEYS=$T/ak" "BRIDGE_SSID=Up" "BRIDGE_SECURITY=sae" "BRIDGE_PASSPHRASE=short"
run "" && ko "lab: a 5-character SAE passphrase accepted" ||
	{ grep -q 'refused by gt-be98-wifi-gen' "$T/out" && ok "lab: the generator refuses a bad passphrase (build fails)" || ko "lab: refused without the generator's reason: $(cat "$T/out")"; }
rtb; conf "SSH_AUTHORIZED_KEYS=$T/ak" "BRIDGE_SSID=Up" "BRIDGE_SECURITY=wep"
run "" && ko "lab: BRIDGE_SECURITY=wep accepted" || ok "lab: BRIDGE_SECURITY=wep refused"
rtb; conf "SSH_AUTHORIZED_KEYS=$T/ak" "BRIDGE_PASSPHRASE='correct horse 1'"
run "" && ko "lab: a passphrase without an SSID accepted" || ok "lab: a passphrase without an SSID refused"
rtb; conf "SSH_AUTHORIZED_KEYS=$T/ak" "BRIDGE_SSID='a&b/c\"d'" "BRIDGE_PASSPHRASE='correct horse 1'"
run ""; [ "$(grep '^ssid=' "$TD/etc/hostapd/networks.conf")" = 'ssid=a&b/c"d' ] && ok "lab: an SSID with sed/awk specials and a quote kept verbatim" || ko "lab: ssid line = $(grep '^ssid=' "$TD/etc/hostapd/networks.conf")"
target; conf "SSH_AUTHORIZED_KEYS=$T/ak" "BRIDGE_SSID=Up"
run "" && ko "GT-BE98 target: BRIDGE_SSID accepted" || { grep -q 'no first-boot client bridge' "$T/out" && ok "GT-BE98 target: BRIDGE_SSID refused (no bridge default)" || ko "GT-BE98 target: refused without the reason: $(cat "$T/out")"; }
for k in BRIDGE_SSID BRIDGE_PASSPHRASE; do
	rtb; conf "SSH_AUTHORIZED_KEYS=$T/ak" "BRIDGE_SSID=Up" "BRIDGE_PASSPHRASE='correct horse 1'"
	if run y; then ko "release accepted $k"; else
		grep -q "must be empty in a release image:.*$k" "$T/out" && ok "release refuses $k" || ko "release refused $k without naming it: $(cat "$T/out")"
	fi
done
rtb; conf "SSH_AUTHORIZED_KEYS=$T/ak"; run "" && [ "$(grep -c '^ssid=' "$TD/etc/hostapd/networks.conf")" = 0 ] &&
	ok "no BRIDGE_*: the default list untouched (the station scans)" || ko "no BRIDGE_*: list changed or refused: $(cat "$T/out")"

# 5. LAB_OVERLAY: replaces existing defaults only (mode kept), before BRIDGE_*
ov() { rm -rf "$T/ov"; mkdir -p "$T/ov/etc/hostapd" "$T/ov/etc/conf.d"; }
rtb; ov
printf '# FIRST-BOOT DEFAULT (lab)\nstation=5gl\nenabled=1\nrepeater=4addr\nvlan=10\n' > "$T/ov/etc/hostapd/networks.conf"
printf 'NETCONSOLE=\nNETCONSOLE_WAIT=7\n' > "$T/ov/etc/conf.d/gt-be98-netconsole"
conf "SSH_AUTHORIZED_KEYS=$T/ak" "LAB_OVERLAY=$T/ov" "BRIDGE_SSID=Up" "BRIDGE_PASSPHRASE='correct horse 1'"
if run ""; then
	grep -qx 'NETCONSOLE_WAIT=7' "$TD/etc/conf.d/gt-be98-netconsole" && ok "lab: LAB_OVERLAY replaced a default" || ko "lab: overlay not applied"
	grep -q 'FIRST-BOOT DEFAULT (lab)' "$TD/etc/hostapd/networks.conf" && grep -qx 'ssid=Up' "$TD/etc/hostapd/networks.conf" &&
		ok "lab: BRIDGE_* filled the overlaid station block" || ko "lab: overlay/bridge order: $(tr '\n' '|' < "$TD/etc/hostapd/networks.conf")"
	[ "$(stat -c %a "$TD/etc/hostapd/networks.conf")" = 600 ] && ok "lab: overlaid list stays 0600" || ko "lab: overlaid list mode $(stat -c %a "$TD/etc/hostapd/networks.conf")"
	grep -q 'overlay: 2 file(s)' "$T/out" && ok "lab: the summary counts the overlay" || ko "lab: no overlay summary: $(tail -1 "$T/out")"
else ko "lab: LAB_OVERLAY refused: $(cat "$T/out")"; fi
rtb; ov; echo x > "$T/ov/etc/conf.d/no-such-default"
conf "SSH_AUTHORIZED_KEYS=$T/ak" "LAB_OVERLAY=$T/ov"
run "" && ko "lab: an overlay file without an image default accepted" || { grep -q 'no such default' "$T/out" && ok "lab: an overlay cannot add a file" || ko "lab: refused without the reason: $(cat "$T/out")"; }
rtb; ov; mkdir -p "$T/ov/usr/sbin"; echo x > "$T/ov/usr/sbin/webui"
conf "SSH_AUTHORIZED_KEYS=$T/ak" "LAB_OVERLAY=$T/ov"
run "" && ko "lab: an overlay outside etc/ accepted" || ok "lab: an overlay outside etc/ refused"
rtb; ov; ln -s /etc/shadow "$T/ov/etc/conf.d/gt-be98-netconsole"
conf "SSH_AUTHORIZED_KEYS=$T/ak" "LAB_OVERLAY=$T/ov"
run "" && ko "lab: a symlink in the overlay accepted" || ok "lab: a symlink in the overlay refused"
rtb; ov; conf "SSH_AUTHORIZED_KEYS=$T/ak" "LAB_OVERLAY=$T/ov"
if run y; then ko "release accepted LAB_OVERLAY"; else
	grep -q "must be empty in a release image:.*LAB_OVERLAY" "$T/out" && ok "release refuses LAB_OVERLAY" || ko "release refused LAB_OVERLAY without naming it: $(cat "$T/out")"
fi

# 6. [BOARD-GATE] a GT-BE98 tree (no board line): the release-file argument the
# generator now gets changes nothing (WEBUI_PASSWORD is salted at random,
# so its hash form stands in). The same runs through a copy of the
# script without it must give the same rc, output and tree, byte for byte.
A0=$T/apply-local-conf.nogate.sh
sed 's/GT_BE98_RELEASE_FILE=[^ ]* sh "$G"/sh "$G"/' "$A" > "$A0"
[ "$(cmp -l "$A" "$A0" 2>/dev/null | wc -l)" -gt 0 ] && [ "$(diff "$A" "$A0" | grep -c '^<')" = 1 ] &&
	ok "GT-BE98 twin: the ungated copy differs in the one generator line" || ko "GT-BE98 twin: the strip did not take exactly one line"
gtt() {	# GT-BE98 tree, case $1: plain | gen (a bridge default reaching the generator)
	target; mkdir -p "$TD/etc/hostapd"; cp "$G" "$TD/usr/sbin/gt-be98-wifi-gen"
	[ "$1" = gen ] || return 0
	cp "$B86/networks.conf" "$TD/etc/hostapd/networks.conf"
	cp "$B86/gt-be98-networks.conf" "$TD/etc/gt-be98-networks.conf"
}
twin() {	# case conf-args... -> both runs compared
	c=$1; shift
	for v in new old; do
		gtt "$c"; conf "$@"
		[ $v = new ] && s=$A || s=$A0
		GT_BE98_LOCAL_CONF=$T/conf TARGET_DIR=$TD HOST_DIR=/nonexistent GT_BE98_RELEASE= GT_BE98_BOARD= \
			GT_BE98_RELEASE_FILE=/nonexistent sh "$s" > "$T/out.$v" 2>&1
		echo $? > "$T/rc.$v"; rm -rf "$T/tree.$v"; mv "$TD" "$T/tree.$v"
	done
	cmp -s "$T/rc.new" "$T/rc.old" && cmp -s "$T/out.new" "$T/out.old" && diff -r --no-dereference "$T/tree.new" "$T/tree.old" > /dev/null &&
		ok "GT-BE98 twin ($c, rc $(cat "$T/rc.new")): $* identical" || ko "GT-BE98 twin ($c): $* differs: $(diff "$T/out.new" "$T/out.old" | head -3)"
}
twin plain "SSH_AUTHORIZED_KEYS=$T/ak" "SSH_HOSTKEY_DIR=$T/hk" "WEBUI_PASSWORD_HASH=ab:0123456789012345678901234567890123456789012345678901234567890abc" "NETCONSOLE=@/rnr0,6666@192.0.2.9/"
twin plain "SSH_AUTHORIZED_KEYS=$T/ak" "BRIDGE_SSID=Up"
twin gen "SSH_AUTHORIZED_KEYS=$T/ak" "BRIDGE_SSID=Up" "BRIDGE_PASSPHRASE='correct horse 1'"
twin gen "SSH_AUTHORIZED_KEYS=$T/ak" "BRIDGE_SSID=Up" "BRIDGE_SECURITY=sae" "BRIDGE_PASSPHRASE=short"

echo "apply-local-conf release test: $pass passed, $fail failed"
[ $fail = 0 ]
