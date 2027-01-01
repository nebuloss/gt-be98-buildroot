#!/bin/sh
# shellcheck shell=busybox
# SPDX-License-Identifier: GPL-2.0
# Offline test of sbin/gt-be98-wps (no device, no root):
#   sh test/gt-be98-wps-test.sh
# A real plan and configs from sbin/gt-be98-wifi-gen (a network with wps=1,
# and the control without), a fake hostapd_cli that logs its arguments and
# answers OK (or FAIL with FAKE_FAIL=1).
set -u
here=$(cd "$(dirname "$0")" && pwd)
# [MAC-ALLOC] the generator (or a copy of it) finds its allocator here
export GT_BE98_MACALLOC="$here/../src/sbin/gt-be98-macalloc"
W="$here/../src/sbin/gt-be98-wps"
G="$here/../src/sbin/gt-be98-wifi-gen"
SH=${SH:-sh}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0 n=0
check() {	# name expected actual
	n=$((n + 1))
	if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi
}
M="2g=00:00:5e:00:53:a0 5gl=00:00:5e:00:53:a4 5gh=00:00:5e:00:53:a8 6g=00:00:5e:00:53:ac"
mkdir -p "$T/run/gt-be98-wifi" "$T/bin"
cat > "$T/bin/hostapd_cli" <<EOF
#!/bin/sh
echo "\$*" >> "$T/cli.log"
case "\$*" in *wps_get_status*) printf 'PBC Status: Disabled\nLast WPS result: None\n'; exit 0 ;; esac
[ "\${FAKE_FAIL:-0}" = 1 ] && { echo FAIL; exit 0; }
echo OK
EOF
chmod +x "$T/bin/hostapd_cli"
render() {	# render LIST: the service layout, $STATE/gen
	rm -rf "$T/run/gt-be98-wifi/gen"
	$SH "$G" -n "$1" -o "$T/run/gt-be98-wifi/gen" -m "$M" -x /run/hostapd 2> "$T/gen.err" || { echo "FAIL render"; fail=1; }
}
wps() { : > "$T/cli.log"; GT_BE98_RUN="$T/run" GT_BE98_HOSTAPD_CLI="$T/bin/hostapd_cli" $SH "$W" "$@" 2> "$T/err"; }

printf 'network=1\nssid=w\nsecurity=psk2sae\npassphrase=password1\nbands=5gl 2g 6g\nvlan=10\nwps=1\nnetwork=2\nssid=x\nsecurity=psk2\npassphrase=password2\nbands=2g 5gl\nvlan=20\n' > "$T/on"
render "$T/on"
wps pbc; check "pbc: exit 0, one wps_pbc on the first WPS BSS" "0|-p /run/hostapd -i bcawl3 wps_pbc" "$?|$(cat "$T/cli.log")"
wps pin 12345670; check "pin 8 digits, valid checksum: wps_pin any, 120 s" "0|-p /run/hostapd -i bcawl3 wps_pin any 12345670 120" "$?|$(cat "$T/cli.log")"
wps pin 1234; check "pin 4 digits: accepted" "0" "$?"
wps pin 12345678; check "pin with a wrong checksum: refused, hostapd not asked" "1|" "$?|$(cat "$T/cli.log")"
wps pin 12a4; check "pin not digits: refused" "1" "$?"
wps pin 123456; check "pin 6 digits: refused" "1" "$?"
wps cancel; check "cancel: wps_cancel" "0|-p /run/hostapd -i bcawl3 wps_cancel" "$?|$(cat "$T/cli.log")"
wps status > "$T/st"; check "status: every WPS BSS, prefixed (2.4 and 5 GHz; never the 6 GHz or the non-WPS BSS)" "0|bcawl3: PBC Status: Disabled|bcawl0: PBC Status: Disabled|2" \
	"$?|$(grep 'PBC Status' "$T/st" | tr '\n' '|' | sed 's/|$//')|$(grep -c wps_get_status "$T/cli.log")"
FAKE_FAIL=1 wps pbc; check "hostapd answers FAIL: exit 1, said" "1 yes" "$? $(grep -q 'hostapd answered: FAIL' "$T/err" && echo yes || echo no)"
wps; check "no command: usage, exit 2" "2" "$?"
wps pbc extra; check "pbc with an argument: usage, exit 2" "2" "$?"
# control: no network has wps=1 -> refused, hostapd never asked
printf 'network=2\nssid=x\nsecurity=psk2\npassphrase=password2\nbands=2g 5gl\nvlan=20\n' > "$T/off"
render "$T/off"
wps pbc; check "WPS off: pbc refused, hostapd not asked" "1||yes" "$?|$(cat "$T/cli.log")|$(grep -q 'WPS is off' "$T/err" && echo yes || echo no)"
rm -rf "$T/run/gt-be98-wifi/gen"
wps pbc; check "service not running (no plan): refused" "1" "$?"

# ---- the enrollee (join) and the button (lane wps-sta 12-08) ----
# fakes: wpa_supplicant writes the credential the registrar would hand out (FAKE_CRED pass|hex|none|ctl)
# into its update_config file, wpa_cli answers PONG/OK and logs, gt-be98-wifi-sta logs and answers freq
# (FAKE_FREQ), ip/iw log, the reload logs
cat > "$T/bin/wpa_supplicant" <<EOF
#!/bin/sh
echo "wpa_supplicant \$*" >> "$T/seq"
c=; while [ \$# -gt 0 ]; do [ "\$1" = -c ] && c=\$2; [ "\$1" = -P ] && echo 999999 > "\$2"; shift; done
case "\${FAKE_CRED:-pass}" in
pass) printf 'network={\n\tssid="home net"\n\tpsk="pass word1"\n\tkey_mgmt=WPA-PSK\n}\n' >> "\$c" ;;
hex) printf 'network={\n\tssid="home"\n\tpsk=00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff\n}\n' >> "\$c" ;;
ctl) printf 'network={\n\tssid="a\001b"\n\tpsk="password1"\n}\n' >> "\$c" ;;
esc) printf '%s\n' 'network={' '	ssid="x\\nnetwork=9"' '	psk="pa\\tss\\word1"' '}' >> "\$c" ;;
esac
exit 0
EOF
cat > "$T/bin/wpa_cli" <<EOF
#!/bin/sh
case "\$*" in *ping) echo PONG; exit 0 ;; esac
echo "wpa_cli \$*" >> "$T/seq"; echo OK
EOF
cat > "$T/bin/fsta" <<EOF
#!/bin/sh
echo "sta \$*" >> "$T/seq"
[ "\$1" = freq ] && [ -n "\${FAKE_FREQ:-}" ] && { echo "\$FAKE_FREQ"; exit 0; }
[ "\$1" = freq ] && exit 1
exit 0
EOF
printf '#!/bin/sh\necho "reload" >> "%s/seq"\n' "$T" > "$T/bin/freload"
printf '#!/bin/sh\necho "ip $*" >> "%s/seq"\n' "$T" > "$T/bin/ip"
printf '#!/bin/sh\necho "iw $*" >> "%s/seq"\n' "$T" > "$T/bin/iw"
chmod +x "$T/bin/"*
mkdir -p "$T/sys"
ej() {	# the enrollee: the fakes on PATH
	: > "$T/seq"; : > "$T/cli.log"
	PATH="$T/bin:$PATH" GT_BE98_RUN="$T/run" GT_BE98_HOSTAPD_CLI="$T/bin/hostapd_cli" GT_BE98_WIFI_STA="$T/bin/fsta" \
	GT_BE98_WIFI_RELOAD="$T/bin/freload" GT_BE98_WIFI_NETWORKS="$T/nets" GT_BE98_JOIN_WAIT=2 GT_BE98_SYSNET="$T/sys" \
	$SH "$W" "$@" 2> "$T/err"
}
printf 'country=FR\nstation=5gh\nssid=old\nsecurity=sae\npassphrase=oldpassword\nbssid=02:00:00:00:00:01\nrepeater=4addr\nnetwork=1\nssid=w\nsecurity=psk2sae\npassphrase=password1\nbands=2g\nvlan=10\n' > "$T/nets"
cp "$T/nets" "$T/nets.orig"
render "$T/nets"
ej join; check "join: exit 0, the station stopped, a 3-address join, wps_pbc, the reload" "0|sta down bcawl1|iw dev bcawl1 set 4addr off|wpa_cli -p $T/run/gt-be98-wps-join/ctrl -i bcawl1 wps_pbc|reload" \
	"$?|$(grep -E '^(sta down|iw dev|wpa_cli|reload)' "$T/seq" | tr '\n' '|' | sed 's/|$//')"
check "join: the station= block now holds the credential (psk2sae), bssid= gone, repeater= and the networks kept" \
	"country=FR|station=5gh|ssid=home net|security=psk2sae|passphrase=pass word1|repeater=4addr|network=1|ssid=w" \
	"$(head -n 8 "$T/nets" | tr '\n' '|' | sed 's/|$//')"
check "join: the list keeps 12 lines (3 replaced, bssid= dropped), mode 600, no temporary file left" "12 600 0 0" \
	"$(wc -l < "$T/nets" | tr -d ' ') $(stat -c %a "$T/nets") $(ls "$T/run" | grep -c wps-join) $(ls "$T" | grep -c 'nets.wps-new')"
check "join: the log names the SSID, never the passphrase" "yes no" "$(grep -q "SSID 'home net'" "$T/err" && echo yes || echo no) $(grep -q 'pass word1' "$T/err" && echo leak || echo no)"
cp "$T/nets.orig" "$T/nets"
FAKE_CRED=hex ej join backhaul; check "join backhaul: wps_pbc multi_ap=1, a 64-hex credential is psk2, repeater=multiap replaces repeater=4addr" \
	"0|yes|ssid=home|security=psk2|passphrase=00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff|repeater=multiap|1" \
	"$?|$(grep -q 'wps_pbc multi_ap=1' "$T/seq" && echo yes || echo no)|$(sed -n '3,6p' "$T/nets" | tr '\n' '|' | sed 's/|$//')|$(grep -c '^repeater=' "$T/nets")"
cp "$T/nets.orig" "$T/nets"
FAKE_CRED=none ej join; check "join, no registrar: exit 1, the list unchanged, the station back (reload)" "1 same yes" \
	"$? $(cmp -s "$T/nets" "$T/nets.orig" && echo same || echo changed) $(grep -qx reload "$T/seq" && echo yes || echo no)"
FAKE_CRED=ctl ej join; check "join, an SSID with a control character: refused, the list unchanged" "1 same" "$? $(cmp -s "$T/nets" "$T/nets.orig" && echo same || echo changed)"
cp "$T/nets.orig" "$T/nets"
FAKE_CRED=esc ej join; check "join, a backslash in the name and the passphrase: kept as it is, no line more" "0 yes yes 0" \
	"$? $(grep -qxF 'ssid=x\nnetwork=9' "$T/nets" && echo yes || echo no) $(grep -qxF 'passphrase=pa\tss\word1' "$T/nets" && echo yes || echo no) $(grep -c '^network=9' "$T/nets")"
cp "$T/nets.orig" "$T/nets"
ej join extra; check "join with a wrong argument: usage, exit 2" "2" "$?"
# the button: a station not associated -> join; on a leaf (bhtrunk) -> join backhaul; associated with a WPS network -> pbc
ej button; check "button, station not associated, no WPS network: join (the registrar not asked)" "yes|" "$(grep -q 'wps_pbc$' "$T/seq" && echo yes || echo no)|$(cat "$T/cli.log")"
printf 'country=FR\nstation=5gh\nssid=old\nsecurity=sae\npassphrase=oldpassword\nnetwork=1\nssid=w\nsecurity=psk2sae\npassphrase=password1\nbands=2g\nvlan=10\nwps=1\n' > "$T/nets"
render "$T/nets"
FAKE_FREQ=5745 ej button; check "button, station associated and a WPS network: pbc as registrar, no join" "0|no|-p /run/hostapd -i bcawl3 wps_pbc" \
	"$?|$(grep -q wpa_supplicant "$T/seq" && echo yes || echo no)|$(cat "$T/cli.log")"
ej button; check "button, station NOT associated (a WPS network too): join" "yes|" "$(grep -q 'wps_pbc$' "$T/seq" && echo yes || echo no)|$(cat "$T/cli.log")"
printf 'country=FR\nstation=5gh\nssid=bh\nsecurity=sae\npassphrase=saepassword1\nrepeater=multiap\ntrunk=1\nnetwork=1\nssid=w\nsecurity=sae\npassphrase=password1\nbands=2g\nvlan=10\n' > "$T/nets"
render "$T/nets"
ej button; check "button on a mesh leaf (bhtrunk): join backhaul" "yes" "$(grep -q 'wps_pbc multi_ap=1' "$T/seq" && echo yes || echo no)"
# no station= at all: the button stays the registrar's
render "$T/on"; printf 'network=1\nssid=w\n' > "$T/nets"
ej button; check "button, no station: pbc (registrar)" "0|-p /run/hostapd -i bcawl3 wps_pbc" "$?|$(cat "$T/cli.log")"
ej join; check "join without a station= block: refused" "1 yes" "$? $(grep -q 'no station= block' "$T/err" && echo yes || echo no)"

if [ $fail = 0 ]; then echo "ALL OK ($n checks)"; else echo "FAILED"; fi
exit $fail
