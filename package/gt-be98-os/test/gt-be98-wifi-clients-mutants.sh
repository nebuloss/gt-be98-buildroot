#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Mutants of "block a device" (block= of a network) and "move it to another band" (gt-be98-wifi-steer move): each
# takes one rule out of the generator, the service or the steer daemon, and the part of the suites that holds it must
# go RED. No device, no root; side by side, about a minute.   sh test/gt-be98-wifi-clients-mutants.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d) || exit 2
trap 'rm -rf "${T:?}"' EXIT
mkdir -p "$T/part"
g=$here/gt-be98-wifi-gen-test.sh v=$here/gt-be98-wifi-service-test.sh
{ sed '/^# ---- no installed script may/,$d' "$g"; sed -n '/^net() {/p' "$g"
  echo 'refuse() { gen "$2"; r=$?; check "refused: $1" 1 "$r"; }'
  sed -n '/^# ---- 10a2\. /,/^# ---- /p' "$g"; echo 'exit $fail'; } > "$T/part/gen"
{ sed '/^# 1\. first start: one process/,$d' "$v"
  sed -n '/^# 15c\. \[clients\]/,/^# 16\. a monitor/p;/^# ---- \[MLO\] the AP MLD/,/^# a link radio.s change (6 GHz/p' "$v"; echo 'exit $fail'; } > "$T/part/service"
cp "$here/gt-be98-wifi-steer-test.sh" "$T/part/steer"
run() {	# run DIR PART
	mkdir -p "$T/$1/test"; cp "$T/part/$2" "$T/$1/test/t.sh"
	timeout 110 sh "$T/$1/test/t.sh" > "$T/$1/log" 2>&1; echo $? > "$T/$1/rc"
}
tree() { mkdir -p "$T/$1"; cp -R "$here/../src" "$T/$1/src"; }
k=0
mutant() {	# mutant gen|service|steer|steer-gen NAME SED-EXPRESSION
	case $1 in gen) f=sbin/gt-be98-wifi-gen ;; service) f=init.d/gt-be98-wifi ;; steer) f=sbin/gt-be98-wifi-steer ;; steer-gen) f=sbin/gt-be98-wifi-gen ;; esac
	k=$((k + 1)); tree $k; echo "$1: $2" > "$T/$k/name"
	sed "$3" "$here/../src/$f" > "$T/$k/src/$f"
	if cmp -s "$here/../src/$f" "$T/$k/src/$f"; then echo same > "$T/$k/rc"; else run $k "${1%-gen}" & fi
}
for p in gen service steer; do tree given-$p; run given-$p $p & done
mutant gen "a link of an MLD without its network's list" 's/ blof\[ci\] = mx;//'
mutant gen "the hidden half of owe-transition open to a blocked client" 's/; blof\[ci\] = i$//'
mutant gen "a placeholder open to a blocked client" '/blof\[ci\] = mldi/d'
mutant gen "one client twice" 's/if ((ci, v) in blkseen) nerrf/if (0) nerrf/'
mutant gen "65 clients" 's/ && nblk\[ci\] < 64)/ \&\& nblk[ci] < 65)/'
mutant gen "a group address" 's/(k == "block" && parsemac(v, tmo) && tmo\[0\] % 2 == 0/(k == "block" \&\& parsemac(v, tmo)/'
mutant gen "upper case kept" '/k == "block" && parsemac/,/blkseen/s/v = tolower(v)/v = v/'
mutant gen "no deny_mac_file" '/print "deny_mac_file=" df > f/d'
mutant gen "the repeater's AP open to a blocked client" '/blkseen\[ci, blk\[i, j\]\] = 1/d'
mutant gen "the repeater's AP has every network's list" 's/if (!bh\[i\] \&\& vlan\[i\] == stvlan)/if (!bh[i])/'
mutant gen "every later key is left out" 's/k ~ \/^opt_\[a-z0-9_\]+\$\/) warn/1) warn/'
mutant gen "a later opt_ key costs the network" '/k ~ \/^opt_\[a-z0-9_\]+\$\/) warn/d'
mutant gen "the prefix without the underscore is enough" 's/\^opt_\[a-z0-9_\]+\$/^opt/'
mutant gen "the warning shows the value" 's/" k " ignored: this system does not know it")$/" k "=" v " ignored: this system does not know it")/'
mutant gen "no feature word for multi-link" '/	feature block_mlo 1/d'
# only these devices (allow=)
mutant gen "allow: no mode line: open to everybody" 's/print "macaddr_acl=1" > f; print "accept_mac_file=" af > f$/print "accept_mac_file=" af > f/'
mutant gen "allow: a blocked device let in" 's/if (!((di, alw\[di, dj\]) in blkseen)) print/print/'
mutant gen "allow: an empty list opens the network" 's/^				if (di in alon) {/				if (nalw[di]) {/;s/print alw\[di, dj\] > af/{ print alw[di, dj] > af; nz = 1 }/;s/^					print "macaddr_acl=1" > f;/					if (nz) print "macaddr_acl=1" > f;/'
mutant gen "allow: the list of the network's id, not of the one it belongs to" 's/^				if (di in alon) {/				di = i; if (di in alon) {/'
mutant gen "allow: an unreadable value opens the network" 's/^\(.*nalw\[ci\] >= 64) \)nerrf(.*refused")$/\1delete alon[ci]/'
mutant gen "allow: a group address" 's/if (!parsemac(v, tmo) || tmo\[0\] % 2 || nalw/if (!parsemac(v, tmo) || nalw/'
mutant gen "allow: 65 devices" 's/ nalw\[ci\] >= 64)/ nalw[ci] >= 65)/'
mutant gen "allow: one device twice" 's/else if ((ci, v) in alwseen) nerrf/else if (0) nerrf/'
mutant gen "allow: upper case kept" 's/alon\[ci\] = 1; v = tolower(v)/alon[ci] = 1/'
mutant gen "allow: the repeater's AP open" 's/^			if (m == 1) {/			if (0) {/'
mutant gen "allow: the repeater's AP closed beside an open network" 's/ else m = 2 }$/ }/'
mutant gen "allow: the repeater's AP beside a list that cannot be read" 's/{ if (i in alon) { if (!m) m = 1 }/{ if (nalw[i] || !(i in alon)) { if (nalw[i]) { if (!m) m = 1 } else m = 2 } }/;s/ } else m = 2 }$/ } }/'
mutant gen "allow: WPS without a word" '/joins by WPS or a QR code must be on the list/d'
mutant gen "allow: no feature word" '/	feature allow 1/d'
mutant service "allow: whoever left the list stays" 's/raw ACCEPT_ACL DEL_MAC/raw ACCEPT_ACL NOP/'
mutant service "allow: the links of an MLD forgotten" '/^allow_apply/,/^}/s/\[ -e "\$s" \] \&\& k="\$k \${s##\*\/}"/:/'
mutant service "allow: pushed again each time" '/^allow_apply/,/^}/s/in_list "\$shown" "\$m" \&\& continue/:/'
mutant service "allow: a refusal goes unsaid" '/change(s) of the allowed-device list"$/d'
mutant service "allow: not pushed after an apply" 's/^	allow_apply$/	:/'
mutant steer "allow: a hold beside an accept list" '/gen\/allow-\$y" \] \&\& continue/d'
mutant steer-gen "allow: a kick beside an accept list" '/opt_kick_weak=1 ignored: not on a network for listed/d'
# [DPP] the codes (section 15d of the service's tests runs with the part)
mutant service "a code not bound to its network" 's/^		dpp_bind "\$ifn" "\$bid" "\$obj" || .*/		:/'
mutant service "a code word not bound to its network" 's/^			dpp_bind "\$ifn" "\$bid" "\$obj" || .*/			:/'
mutant service "a code that could not be bound stays" 's/^	dpp_cmd "\$1" "DPP_BOOTSTRAP_REMOVE \$2" > .*/	:/'
mutant service "every BSS hands out its own network again" 's/^		obj="\(.*\)"$/&; dpp_cmd "$ifn" "SET dpp_configurator_params  $obj" > \/dev\/null/'
mutant service "a code outlives another password" 's/^	\[ "\$was" = "\$is" \] && \[ -n "\$k" \] \&\&/	[ -n "$k" ] \&\&/'
mutant service "a code word outlives another password" 's/^	elif \[ "\$(sed -n 2p "\$f")" != "\$all" \]; then st=old; fi/	fi/'
mutant service "a word's record outlives its network" 's/ "\${k%.key}.pkex"$//'
mutant service "a key without a record is taken over" 's/^	if \[ -n "\$k" \]; then	# (or nobody.*/	if [ -n "$k" ] \&\& [ -n "$was" ]; then/'
mutant service "spaces around = make a new key each time" 's/; sub(\/\[ \\t\]\*=\[ \\t\]\*\/, "=") }/ }/'
mutant service "a code outlives its network" 's/^	dpp_forget$/	:/'
mutant service "a list that cannot be read forgets every code" 's/^	\[ -f "\$f" \] || return 0		# no list.*/	:/'
mutant service "an unblock is not pushed" 's/\[ -s "\$f" \] || \[ -s "\$STATE\/deny\/\$i" \] ||/[ -s "$f" ] ||/'
mutant service "hostapd asked although nobody is blocked" 's/\[ -s "\$f" \] || \[ -s "\$STATE\/deny\/\$i" \] || {.*/:/'
mutant service "the links of an MLD forgotten" 's/\[ -e "\$s" \] && k="\$k \${s##\*\/}"/:/'
mutant service "a refused change is forgotten" 's/if \[ "\$bad" = 0 \]; then cp/if :; then cp/'
mutant service "pushed again each time" 's/\[ -n "\$m" \] && ! in_list "\$shown" "\$m" || continue/[ -n "$m" ] || continue/'
mutant service "no DEL_MAC" 's/raw DENY_ACL DEL_MAC/raw DENY_ACL NOP/'
mutant service "the file named in gen.new" 's/^\(.*\)\\(accept\\|deny\\)_mac_file=\$STATE\/gen.new/\1\\(accept\\)_mac_file=$STATE\/gen.new/'
mutant service "old records stay" 's/{ x = 1 } END { exit !x }. "\$plan" || rm -f "\$f"/{ x = 1 } END { exit !x }'"'"' "$plan" || :/'
mutant steer "blocked not known on a link" 's/deny-\$(ndev "\$1")"/deny-$1"/'
mutant steer "the start clears blocked clients" 's/^			blocked "\$ifn" "\$mac" && continue/			:/'
mutant steer "a release unblocks" 's/^	blocked "\$ifn" "\$mac" || rc=/	rc=/'
mutant steer "a blocked client is held" 's/^			blocked "\$y" "\$mac" && continue.*/			:/'
mutant steer-gen "kick without steering" 's/if (kick\[i\] \&\& !steer\[i\]) {/if (0) {/; s/if (steer\[i\] \&\& kick\[i\]) print/if (kick[i]) print/'
mutant steer "kick: without the key" 's/^	grep -qx "kick \$1" "\$PLAN".*/	:/'
mutant steer "kick: again and again" 's/^	\[ "\$t" -ge "\$until" \] || return 1/	:/'
mutant steer "kick: whoever can be asked" 's/|| \[ "\${si%% \*}" != 1 \]; } \&\& kick/|| :; } \&\& kick/'
mutant steer "kick: not after two refusals" 's/{ \[ "\$refs" -ge "\$REFUSE_MAX" \] || \[ "\${si%% \*}" != 1 \]; } \&\& kick/[ "${si%% *}" != 1 ] \&\& kick/'
mutant steer "kick: a strong one too" 's/if \[ "\$kind" = assist \] \&\& {/if {/'
mutant steer "kick: a blocked one" 's/^	blocked "\$ifn" "\$mac" \&\& return 1/	:/'
mutant steer "kick: the release unblocks" 's/^		blocked "\$y" "\$mac" || \[ -f/		[ -f/'
mutant steer "kick: never released" 's/^	kick_release "\$t"$/	:/'
mutant steer "kick: released at once" 's/^KICK_HOLD=10/KICK_HOLD=0/'
mutant steer "kick: stays when the daemon stops" 's/^	kick_release all$/	:/'
mutant steer "kick: a killed one's kick stays on 5 GHz" 's/^		case \$ifn in mld\*_link\*) continue ;; esac	# never one.*/		[ "$band" = 2g ] || continue/'
mutant steer "kick: on a multi-link device" 's/^	case \$ifn in mld\*_link\*) return 1 ;; esac/	:/'
mutant steer "move: the first entry, not the live one" 's/^		\[ "\$from" = - \] || \[ "\$why" -lt "\$c" \] || continue/		[ "$from" = - ] || continue/'
mutant steer "move: an entry that is not authorized counts like one that is" 's/(a ? 0 : 100000000)/0/'
mutant steer "move: to a link of its own MLD" 's/^	\[ "\$(ndev "\$c")" = "\$(ndev "\$from")" \] && .*/	:/'
mutant steer "move: a station without BSS Transition" 's/^	\[ "\${si%% \*}" = 1 \] || { log "STEER kind=manual.*/	:/'
mutant steer "move: a band the station cannot use" 's/^	\[ -z "\$why" \] || { log "STEER kind=manual.*/	:/'
wait
bad=0
for p in gen service steer; do
	[ "$(cat "$T/given-$p/rc")" = 0 ] || { echo "RED: $p as it is fails"; grep '^FAIL' "$T/given-$p/log" | head -3; bad=$((bad + 1)); }
done
for i in $(seq 1 $k); do
	case $(cat "$T/$i/rc") in
	same) echo "BAD      $(cat "$T/$i/name"): the expression changed nothing"; bad=$((bad + 1)) ;;
	0) echo "SURVIVED $(cat "$T/$i/name")"; bad=$((bad + 1)) ;;
	*) echo "killed   $(cat "$T/$i/name") ($(grep -c '^FAIL ' "$T/$i/log") FAIL)" ;;
	esac
done
echo "$k mutants, $bad not as expected"
[ $bad = 0 ]
