#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Mutants of until= (a network that ends by itself): each takes one rule out of the generator or of gt-be98-wifi-sched,
# and the part of the suites that holds it must go RED. No device, no root; all at once, some seconds.
#   sh test/gt-be98-wifi-until-mutants.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d) || exit 2
trap 'rm -rf "${T:?}"' EXIT
mkdir -p "$T/part"
g=$here/gt-be98-wifi-gen-test.sh
{ sed '/^# ---- no installed script may/,$d' "$g"; sed -n '/^net() {/p;/^plan_bss()/p' "$g"
  echo 'refuse() { gen "$2"; r=$?; check "refused: $1" 1 "$r"; }'
  sed -n '/^# until=: a network/,/^# the limit counts/p' "$g"; echo 'echo "$n checks"; exit $fail'; } > "$T/part/gen"
cp "$here/gt-be98-wifi-sched-test.sh" "$T/part/sched"
run() { mkdir -p "$T/$1/test"; cp "$T/part/$2" "$T/$1/test/t.sh"; timeout 110 sh "$T/$1/test/t.sh" > "$T/$1/log" 2>&1; echo $? > "$T/$1/rc"; }
k=0
mutant() {	# mutant gen|sched NAME SED-EXPRESSION
	k=$((k + 1)); mkdir -p "$T/$k"; cp -R "$here/../src" "$T/$k/src"; echo "$1: $2" > "$T/$k/name"
	sed "$3" "$here/../src/sbin/gt-be98-wifi-$1" > "$T/$k/src/sbin/gt-be98-wifi-$1"
	if cmp -s "$here/../src/sbin/gt-be98-wifi-$1" "$T/$k/src/sbin/gt-be98-wifi-$1"; then echo same > "$T/$k/rc"; else run $k "$1" & fi
}
for p in gen sched; do mkdir -p "$T/given-$p"; cp -R "$here/../src" "$T/given-$p/src"; run given-$p $p & done
mutant gen "on without a trusted time" 's/if (!tsec || tsec >= unt\[i\]) noff/if (tsec >= unt[i]) noff/'
mutant gen "a minute too long" 's/tsec >= unt\[i\]) noff/tsec >= unt[i] + 60) noff/'
mutant gen "one second too long" 's/tsec >= unt\[i\]) noff/tsec > unt[i]) noff/'
mutant gen "never over" 's/^	for (i in unt) if (!tsec.*/	;/'
mutant gen "the hidden half of owe-transition stays" 's/^		if (i in unt) unt\[ci\] = unt\[i\]$/		;/'
mutant gen "on a multi-link network" '/mld_ap=1 refused with until=/d'
mutant gen "the state not told to the daemon" 's/if ((nsch\[i\] != "" || (i in unt)) \&\& !owetp/if (nsch[i] != "" \&\& !owetp/'
mutant gen "any number" 's/k == "until" \&\& v ~ .*\$\/) unt/k == "until" \&\& isnum(v)) unt/'
mutant gen "no feature word" '/^	feature until 1$/d'
mutant gen "-T takes any third field" 's/^case "\$NOW" in ?.*esac ;; esac	# the seconds.*/t=$(echo "$NOW" | cut -c1-7)/'
mutant sched "a list with until= alone is not looked at" 's/\\(schedule\\|until\\)=/schedule=/'
mutant sched "the seconds not passed on" 's/now=\$(cmd_now epoch)/now=$(cmd_now)/'
mutant sched "the web UI gets the seconds too" 's/^	if \[ "\${1:-}" = epoch \]; then echo "\$d"; else.*/	echo "$d"/'
wait
bad=0
for p in gen sched; do [ "$(cat "$T/given-$p/rc")" = 0 ] || { echo "RED: $p as it is fails"; grep '^FAIL' "$T/given-$p/log" | head -3; bad=$((bad + 1)); }; done
for i in $(seq 1 $k); do
	case $(cat "$T/$i/rc") in
	same) echo "BAD      $(cat "$T/$i/name"): the expression changed nothing"; bad=$((bad + 1)) ;;
	0) echo "SURVIVED $(cat "$T/$i/name")"; bad=$((bad + 1)) ;;
	*) echo "killed   $(cat "$T/$i/name") ($(grep -c '^FAIL ' "$T/$i/log") FAIL)" ;;
	esac
done
echo "$k mutants, $bad not as expected"
[ $bad = 0 ]
