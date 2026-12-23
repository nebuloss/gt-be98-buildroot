#!/bin/sh
# wpa-quick-rescan-test.sh: the rules of the wpa_supplicant patch 0001 (look for a lost AP on its own channel first),
# run on the host: wpas_note_other_bss() and wpas_quick_rescan_freq() are taken from the patch file, compiled
# against the few fields they read, and checked with a table.
#
#   sh test/wpa-quick-rescan-test.sh              the table
#   sh test/wpa-quick-rescan-test.sh --selftest   + mutants of the two functions: each must turn it red
# Exit 0 green, 1 red, 3 refused (no host C compiler or python3).
# Bound: the decision only. That the scan it asks for is one channel, and the full scan after it, is wpa_supplicant's own
# code around it: a box reading (the lab's fast-join arm).
set -u
here=$(cd "$(dirname "$0")" && pwd)
PATCH=${WPA_QUICK_PATCH:-$here/../../../board/gt-be98-mainline/patches/wpa_supplicant/0001-quick-rescan-after-a-lost-connection.patch}
CC=${CC:-cc}
command -v "$CC" > /dev/null 2>&1 && command -v python3 > /dev/null 2>&1 || { echo "refused: needs $CC and python3"; exit 3; }
w=$(mktemp -d) || exit 1
trap 'rm -rf "$w"' EXIT

cat > "$w/stub.h" <<'EOF'
#include <stdio.h>
#include <stddef.h>
#include <string.h>
#include <stdbool.h>
typedef unsigned char u8; typedef unsigned short u16;
#define os_memcmp memcmp
#define ether_addr_equal(a, b) (memcmp(a, b, 6) == 0)
enum { WPA_DISCONNECTED, WPA_ASSOCIATING = 5, WPA_4WAY_HANDSHAKE = 7, WPA_COMPLETED = 9 };
enum { WPAS_MODE_INFRA, WPAS_MODE_IBSS };
#define WLAN_REASON_DISASSOC_AP_BUSY 5
#define WLAN_REASON_BSS_TRANSITION_DISASSOC 12
struct wpa_ssid { struct wpa_ssid *next; const u8 *ssid; size_t ssid_len; int mode, bssid_set, disabled, other_bss_seen; };
struct wpa_bss { struct wpa_bss *next; u8 bssid[6]; u8 ssid[32]; size_t ssid_len; };
struct wpa_config { struct wpa_ssid *ssid; };
struct wpa_supplicant { struct wpa_config *conf; struct wpa_ssid *current_ssid; int wpa_state, assoc_freq; unsigned int own_disconnect_req:1;
	int wnm_dialog_token; struct wpa_bss *bss; };
#define dl_list_for_each(i, l, type, m) for (i = *(l); i; i = i->next)
static inline bool wnm_active_bss_trans_mgmt(struct wpa_supplicant *s) { return s->wnm_dialog_token; }
static int wpa_supplicant_enabled_networks(struct wpa_supplicant *s)
{ int n = 0; struct wpa_ssid *i; for (i = s->conf->ssid; i; i = i->next) n += !i->disabled; return n; }
EOF
cat > "$w/main.c" <<'EOF'
#include "stub.h"
#include "fn.h"
static int bad;
#define CK(n, c) do { if (!(c)) { printf("FAIL %s\n", n); bad++; } } while (0)
static struct wpa_ssid net, net2; static struct wpa_config conf; static struct wpa_supplicant s; static struct wpa_bss ap1, ap2, other;
static void ap(struct wpa_bss *b, int last, const char *n) { memset(b, 0, sizeof(*b)); b->bssid[0] = 2; b->bssid[5] = last; b->ssid_len = strlen(n); memcpy(b->ssid, n, b->ssid_len); }
static void reset(void)	/* one enabled network "home", connected on 5180, only its AP in the BSS list */
{
	memset(&net, 0, sizeof(net)); memset(&net2, 0, sizeof(net2)); memset(&s, 0, sizeof(s));
	net.ssid = (const u8 *) "home"; net.ssid_len = 4; net2.ssid = (const u8 *) "work"; net2.ssid_len = 4;
	conf.ssid = &net; s.conf = &conf; s.current_ssid = &net; s.wpa_state = WPA_COMPLETED; s.assoc_freq = 5180;
	ap(&ap1, 1, "home"); ap(&ap2, 2, "home"); ap(&other, 3, "homework"); s.bss = &ap1; ap1.next = &other;
}
static int go(int reason, int local) { wpas_note_other_bss(&s); return wpas_quick_rescan_freq(&s, reason, local); }
int main(void)
{
	reset(); CK("one AP, kicked (reason 2): its channel first", go(2, 0) == 5180);
	reset(); CK("one AP, beacon loss (reason 1)", go(1, 0) == 5180);
	reset(); s.wpa_state = WPA_4WAY_HANDSHAKE; CK("a connection that never completed: the usual scan", go(2, 0) == 0);
	reset(); s.current_ssid = NULL; CK("no current network", go(2, 0) == 0);
	reset(); net.mode = WPAS_MODE_IBSS; CK("not an infrastructure network", go(2, 0) == 0);
	reset(); net.ssid = NULL; net.ssid_len = 0; CK("a wildcard network", go(2, 0) == 0);
	reset(); other.next = &ap2; CK("a second AP of the network: the usual scan", go(2, 0) == 0);
	reset(); other.next = &ap2; go(2, 0); other.next = NULL; CK("... also after the BSS list forgot it", go(2, 0) == 0);
	reset(); other.next = &ap2; net.bssid_set = 1; CK("... unless bssid= ties us to this one", go(2, 0) == 5180);
	reset(); ap2.bssid[5] = 1; other.next = &ap2; CK("the same BSSID twice is one AP", go(2, 0) == 5180);
	reset(); CK("reason 5, the AP is busy", go(5, 0) == 0);
	reset(); CK("reason 12, BSS transition", go(12, 0) == 0);
	reset(); CK("reason 5 of our own making", go(5, 1) == 5180);
	reset(); net.bssid_set = 1; CK("reason 12 even with bssid=", go(12, 0) == 0);
	reset(); s.wnm_dialog_token = 7; CK("a BSS transition is open", go(2, 0) == 0);
	reset(); s.own_disconnect_req = 1; CK("we leave for another network", go(3, 1) == 0);
	reset(); net.next = &net2; CK("two enabled networks", go(2, 0) == 0);
	reset(); net.next = &net2; net2.disabled = 1; CK("the second one disabled", go(2, 0) == 5180);
	return bad ? 1 : 0;
}
EOF
run() {	# $1 = a patch file
	python3 -I - "$1" "$w/fn.h" <<'EOF' || return 1
import re, sys
add = '\n'.join(l[1:] for l in open(sys.argv[1]).read().split('\n') if l.startswith('+') and not l.startswith('+++'))
out = ''
for sig in ('static void wpas_note_other_bss(', 'static int wpas_quick_rescan_freq('):
    i = add.find(sig)
    if i < 0:
        print('FAIL the patch has no', sig); sys.exit(1)
    j = add.index('\n}\n', i) + 3
    out += add[i:j] + '\n'
# the call sites: noted at every scan result, asked where the rescan is armed, both consumers of the flag present
for want, n in (('wpas_note_other_bss(wpa_s);', 1), ('quick_freq = wpas_quick_rescan_freq(wpa_s, reason_code,', 1),
                ('wpa_s->quick_rescan = 1;', 1), ('wpa_s->quick_rescan = 0;', 1), ('wpa_supplicant_req_new_scan(wpa_s, 0, 0);', 1)):
    if add.count(want) != n:
        print('FAIL call site:', want, add.count(want)); sys.exit(1)
open(sys.argv[2], 'w').write(out)
EOF
	"$CC" -Wall -Werror -o "$w/t" "$w/main.c" 2> "$w/cc.log" || { echo "FAIL the functions do not compile"; sed -n '1,5p' "$w/cc.log"; return 1; }
	"$w/t"
}
if run "$PATCH"; then echo "wpa-quick-rescan: OK (18 cases)"; rc=0; else echo "wpa-quick-rescan: RED"; rc=1; fi
[ "${1:-}" = --selftest ] || exit $rc
[ $rc = 0 ] || exit 1
k=0; n=0
mut() {	# NAME OLD NEW
	n=$((n + 1))
	python3 -I -c 'import sys; s=open(sys.argv[1]).read(); assert sys.argv[3] in s, "anchor missing"; open(sys.argv[2],"w").write(s.replace(sys.argv[3], sys.argv[4], 1))' "$PATCH" "$w/m.patch" "$2" "$3" || { echo "mutant $1: BROKEN"; return; }
	if run "$w/m.patch" > /dev/null 2>&1; then echo "mutant $1: SURVIVED"; else k=$((k + 1)); fi
}
mut other-bss      '!ssid->bssid_set && ssid->other_bss_seen' '0'
mut bssid-set      '!ssid->bssid_set && ssid->other_bss_seen' 'ssid->other_bss_seen'
mut busy           'reason_code == WLAN_REASON_DISASSOC_AP_BUSY ||' '0 ||'
mut transition     'reason_code == WLAN_REASON_BSS_TRANSITION_DISASSOC' '0'
mut local-reason   '!locally_generated &&' '1 &&'
mut btm-open       'wnm_active_bss_trans_mgmt(wpa_s) ||' '0 ||'
mut own-request    'if (wpa_s->own_disconnect_req)' 'if (0)'
mut networks       'wpa_supplicant_enabled_networks(wpa_s) != 1' '0'
mut completed      'wpa_s->wpa_state != WPA_COMPLETED || ' ''
mut same-bssid     '} else if (!ether_addr_equal(bss->bssid,' '} else if (1 || !ether_addr_equal(bss->bssid,'
mut other-ssid     'bss->ssid_len != ssid->ssid_len ||' '0 ||'
mut never-noted    'wpas_note_other_bss(wpa_s);' ';'
echo "mutants: $k killed of $n"; [ $k = $n ]
