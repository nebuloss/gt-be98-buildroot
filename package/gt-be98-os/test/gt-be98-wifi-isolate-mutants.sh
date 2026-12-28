#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Mutants of the client isolation rule for the bridge ports (init.d/gt-be98-wifi
# isolate_ports and gen_networks, sbin/gt-be98-netguard rule 3): each one
# breaks one part of it and test/gt-be98-wifi-isolate-test.sh must go RED.
#   sh test/gt-be98-wifi-isolate-mutants.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
svc=$here/../src/init.d/gt-be98-wifi
ng=$here/../src/sbin/gt-be98-netguard
T=$(mktemp -d) || exit 1
trap 'rm -rf "${T:?}"' EXIT
killed=0 survived=0
if sh "$here/gt-be98-wifi-isolate-test.sh" > "$T/log" 2>&1; then echo "control: the unchanged scripts are green"
else echo "BAD  control: the unchanged scripts are RED"; exit 1; fi
mutant() {	# svc|ng <name> <sed expression>
	cp "$svc" "$T/svc"; cp "$ng" "$T/ng"
	sed -i "$3" "$T/$1"
	if cmp -s "$svc" "$T/svc" && cmp -s "$ng" "$T/ng"; then echo "BAD  $1: $2: the expression changed nothing"; survived=$((survived + 1)); return; fi
	if ! sh -n "$T/$1"; then echo "BAD  $1: $2: not a script any more"; survived=$((survived + 1)); return; fi
	if SVC="$T/svc" NETGUARD="$T/ng" sh "$here/gt-be98-wifi-isolate-test.sh" > "$T/log" 2>&1; then
		echo "SURVIVED $1: $2"; survived=$((survived + 1))
	else
		echo "killed   $1: $2 ($(grep -c '^FAIL' "$T/log") FAIL)"; killed=$((killed + 1))
	fi
}
# the two writers' port names
mutant svc "bcawl* only (the defect)" '/^isolate_ports() {/,/^}/s/bcawl\*|mld\[0-9\]\*)/bcawl*)/'
mutant ng "bcawl* only (the defect)" 's/bcawl\*|mld\[0-9\]\*) case/bcawl*) case/'
mutant svc "mld0 only" '/^isolate_ports() {/,/^}/s/bcawl\*|mld\[0-9\]\*)/bcawl*|mld0)/'
mutant ng "mld0 only" 's/bcawl\*|mld\[0-9\]\*) case/bcawl*|mld0) case/'
mutant svc "no 4-address client port (mld[0-9])" '/^isolate_ports() {/,/^}/s/bcawl\*|mld\[0-9\]\*)/bcawl*|mld[0-9])/'
mutant ng "no 4-address client port (mld[0-9])" 's/bcawl\*|mld\[0-9\]\*) case/bcawl*|mld[0-9]) case/'
mutant svc "any mld* name" '/^isolate_ports() {/,/^}/s/mld\[0-9\]\*)/mld*)/'
mutant svc "any name with mld" '/^isolate_ports() {/,/^}/s/mld\[0-9\]\*)/*mld[0-9]*)/'
mutant ng "any mld* name" 's/mld\[0-9\]\*) case/mld*) case/'
mutant svc "every port (the trunk VLAN too)" '/^isolate_ports() {/,/^}/s/bcawl\*|mld\[0-9\]\*)/*)/'
mutant ng "every port (the trunk VLAN too)" 's/bcawl\*|mld\[0-9\]\*) case/*) case/'
mutant svc "always isolated" '/^isolate_ports() {/,/^}/s/f=off/f=on/'
mutant svc "the listed netdevs ignored" '/^isolate_ports() {/,/^}/s/ \${WIFI_ISOLATE_BSS:-} / /'
mutant ng "the listed netdevs ignored" 's/case " \${ISOLATE_BSS:-} " in \*" \${i%%.sta\[0-9\]\*} "\*) f=1 ;; esac ;; esac/;; esac/'
mutant ng "multicast_to_unicast on mld<k> too" 's/^\t\t\t\tbcawl\*)\tf=\$M2U/\t\t\t\tbcawl*|mld[0-9]*)\tf=$M2U/'
# the list on a shared bridge
mutant svc "the plan's mld line not read" '/^gen_networks() {/,/^}/s/^\t\tmld)\t.*/\t\tmld)\tcontinue ;;/'
mutant svc "the network of the mld line: the last field (a 3rd link)" 's/^\t\tmld)\td=\${d#\* };/\t\tmld)\td=${d##* };/'
mutant svc "the network of the mld line: the radio" 's/^\t\tmld)\td=\${d#\* };/\t\tmld)\t:;/'
mutant svc "mld<k> listed once per link" '/an AP MLD: one bss line per link/,/esac$/s/case " \$iso_bss " in \*" \$b "\*) continue ;; esac/:/'
mutant svc "an AP MLD of any network listed" 's/^\t\t\t\td=\${mlds#\*" \$b:"}; d=\${d%% \*} ;;/\t\t\t\td=${iso_ids##* } ;;/'
mutant svc "the first AP MLD's network for all" 's/^\t\t\t\td=\${mlds#\*" \$b:"}; d=\${d%% \*} ;;/\t\t\t\td=${mlds#*:}; d=${d%% *} ;;/'
mutant svc "the list emptied by a second render" 's/^\t\[ "\${1:-}" = again \] || WIFI_ISOLATE_BSS=$/\tWIFI_ISOLATE_BSS=/'
mutant svc "the list of the last apply kept" 's/^\t\[ "\${1:-}" = again \] || WIFI_ISOLATE_BSS=$/\t:/'
mutant svc "the clock read again by a second render (D-ISO-SCHED-1)" 's/^\tif \[ "\${1:-}" != again \]; then$/\tif :; then/'
mutant svc "whose AP MLD it is: kept from the list before" "s/ mlds='' macs/ macs/"'; s/mlds="$mlds $a/mlds="${mlds:-} $a/'
# the calls in apply_hostapd (the independent read's survivors, 2026-12-23)
mutant svc "apply_hostapd does not call isolate_ports" '/^\tisolate_ports "$brs"$/d'
mutant svc "isolate_ports called before the radios start" '/^\tisolate_ports "$brs"$/d; s/^\t# radios no longer configured$/\tisolate_ports "$brs"/'
mutant svc "l2.conf written after the radios" '/^\twrite_l2$/d; s/^\tisolate_ports "$brs"$/\twrite_l2; isolate_ports "$brs"/'
mutant svc "l2.conf never written by apply_hostapd" '/^\twrite_l2$/d'
# the ports of the 4-address clients on a shared bridge
mutant svc "a 4-address client's port not isolated with its BSS" 's/\${p%%.sta\[0-9\]\*} "\*) f=on/$p "*) f=on/'
mutant ng "a 4-address client's port not isolated with its BSS" 's/\${i%%.sta\[0-9\]\*} "\*) f=1/$i "*) f=1/'
mutant svc "any suffix after a dot cut" 's/\${p%%.sta\[0-9\]\*} "\*) f=on/${p%%.*} "*) f=on/'
mutant ng "any suffix after a dot cut" 's/\${i%%.sta\[0-9\]\*} "\*) f=1/${i%%.*} "*) f=1/'
mutant svc "any .sta* suffix cut" 's/\${p%%.sta\[0-9\]\*} "\*) f=on/${p%%.sta*} "*) f=on/'
mutant ng "any .sta* suffix cut" 's/\${i%%.sta\[0-9\]\*} "\*) f=1/${i%%.sta*} "*) f=1/'
mutant svc "the BSS number cut too (bcawl0-1.sta1 taken for bcawl0)" 's/\${p%%.sta\[0-9\]\*} "\*) f=on/${p%%[-.]*} "*) f=on/'
echo "gt-be98-wifi isolation mutants: $killed killed, $survived survived"
[ $survived = 0 ]
