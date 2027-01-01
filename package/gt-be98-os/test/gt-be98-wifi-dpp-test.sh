#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# test of sbin/gt-be98-wifi-dpp `new` against a made-up hostapd: what it answers when a step is refused, and what it leaves.
# The codes themselves: test/dpp-hwsim-test.sh.   sh test/gt-be98-wifi-dpp-test.sh   (SELFTEST=1: with mutants)
set -u
here=$(cd "$(dirname "$0")" && pwd); P=${DPPBIN:-$here/../src/sbin/gt-be98-wifi-dpp}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; S=$T/run/gt-be98-wifi; fail=0 n=0
check() { n=$((n + 1)); if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi; }
mkdir -p "$T/bin" "$T/sys/wl0"; echo 00:00:5e:00:53:a0 > "$T/sys/wl0/address"
cat > "$T/bin/hostapd_cli" <<'X'
#!/bin/sh
while [ $# -gt 0 ] && [ "$1" != raw ]; do shift; done
c=$2; echo "$c" >> "$FAKE/cmds"
[ -f "$FAKE/bad" ] && echo "$c" | grep -q -f "$FAKE/bad" && { echo FAIL; exit 0; }
case "$c" in
DPP_CONFIGURATOR_ADD*) echo 5 ;; DPP_BOOTSTRAP_GEN*) echo 9 ;; DPP_BOOTSTRAP_GET_URI*) echo "DPP:C:81/6;K:NEW;;" ;;
DPP_CONFIGURATOR_GET_KEY*) echo bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb ;; *) echo OK ;;
esac
X
printf '#!/bin/sh\necho "save $* lock=$([ -d "$FAKE/lock" ] && echo held || echo free)" >> "$FAKE/cmds"\n' > "$T/bin/gt-be98-save"; printf '#!/bin/sh\n:\n' > "$T/bin/logger"; chmod +x "$T/bin/"*
set_up() {
	rm -rf "$S" "$T/keys" "$T/bad" "$T/lock"; mkdir -p "$S/dpp" "$S/gen" "$T/keys"; : > "$T/cmds"
	echo "dpp wl0 1 sae 61 pass=62 0 1 -" > "$S/gen/plan"; echo 1 > "$S/dpp.on"; echo 3 > "$S/dpp/1.bid"; echo "DPP:C:81/6;K:OLD;;" > "$S/dpp/1.uri"; echo aa > "$T/keys/net-1.key"; echo r > "$T/keys/net-1.of"
}
D() { FAKE=$T GT_BE98_RUN=$T/run GT_BE98_DPP_DIR=$T/keys GT_BE98_SYSNET=$T/sys GT_BE98_WIFI_LOCK=$T/lock LOCK_WAIT=0 PATH=$T/bin:$PATH sh "$P" "$@"; }
st() { echo "$(sed -n 's/.*K:\([A-Z]*\).*/\1/p' "$S/dpp/1.uri") $(cut -c1-2 "$T/keys/net-1.key") $(ls "$T/keys" | tr '\n' ' ')$([ -d "$T/lock" ] && echo locked)"; }
set_up; check "new: OK, the old code ended, the new key kept, no lock left" "OK NEW bb net-1.key net-1.of " "$(D new 1) $(st)"
check "new: bound before the old one ends, saved after the lock is free" "SET REMOVE save --local --if-changed lock=free" "$(sed -n 's/^DPP_BOOTSTRAP_SET 9 .*/SET/p; s/^DPP_BOOTSTRAP_REMOVE 3$/REMOVE/p; /^save/p' "$T/cmds" | tr '\n' ' ' | sed 's/ $//')"
for x in "CONFIGURATOR_ADD" "GET_KEY" "BOOTSTRAP_GEN" "BOOTSTRAP_SET" "BOOTSTRAP_REMOVE 3"; do
	set_up; echo "$x" > "$T/bad"; check "new: hostapd refuses $x: ERR, the old code stays, nothing saved" "ERR refused OLD aa net-1.key net-1.of  0" "$(D new 1) $(st) $(grep -c '^save' "$T/cmds")"
done
check "new: the old code could not be ended: the new one is taken away again" 1 "$(grep -c '^DPP_BOOTSTRAP_REMOVE 9$' "$T/cmds")"
set_up; rm "$S/dpp/1.bid"; check "new: the code in force is not known: ERR, hostapd is not asked" "ERR refused OLD aa net-1.key net-1.of  0" "$(D new 1) $(st) $(wc -l < "$T/cmds" | tr -d ' ')"
set_up; mkdir "$T/lock"; echo $$ > "$T/lock/pid"; check "new and add: the service is busy: ERR, its lock stays" "ERR refused ERR refused OLD aa net-1.key net-1.of locked" "$(D new 1) $(D add 1 "DPP:K:MDkwEwYH;;") $(st)"
set_up; mkdir "$T/lock"; echo 999999999 > "$T/lock/pid"; check "new: a lock whose holder is gone is taken" "OK NEW bb net-1.key net-1.of " "$(D new 1) $(st)"
set_up; rm "$S/dpp.on"; check "new: no configurator, no such network" "ERR off ERR network ERR network" "$(D new 1) $(D new 7) $(D new x)"
if [ "${SELFTEST:-0}" = 1 ] && [ $fail = 0 ]; then
	mutant() { sed "$2" "$P" > "$T/m.sh"; if cmp -s "$P" "$T/m.sh"; then echo "BAD      $1"; fail=1; elif DPPBIN=$T/m.sh SELFTEST=0 sh "$0" > /dev/null 2>&1; then echo "SURVIVED $1"; fail=1; else echo "killed   $1"; fi; }
	mutant "OK although the old code works" 's/^		\[ "\$(cmd "\$ifn" "DPP_BOOTSTRAP_REMOVE \$old")" != OK \]; then.*/		{ cmd "$ifn" "DPP_BOOTSTRAP_REMOVE $old" > \/dev\/null; false; }; then/'
	mutant "an unknown old code is passed over" '/the code in force is not known/d'
	mutant "no lock" 's/^	lock$/	:/'
	mutant "not saved" '/^	gt-be98-save --local/,/^		logger/d'
	mutant "the refused new code stays" 's/^		cmd "\$ifn" "DPP_BOOTSTRAP_REMOVE \$n" > .*/		:/'
fi
[ $fail = 0 ] && echo "ALL OK ($n checks)" || echo FAILED
exit $fail
