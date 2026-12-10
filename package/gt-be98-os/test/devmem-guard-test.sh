#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Host test of the devmem boot-state guard (src/devmem_guard.h): the plain
# write refusals and the single --boot-once exception, then mutants of the
# guard, each of which must make the test fail.
#   sh package/gt-be98-os/test/devmem-guard-test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT
CC=${HOSTCC:-cc}
mkdir -p "$T/src" "$T/test"
run() {	# -> rc of the compiled test over $T/src/devmem_guard.h
	$CC ${WERR:-} -O1 -o "$T/t" "$T/test/devmem-guard-test.c" 2>"$T/cc" || { echo "  (compile failed: $(head -c 200 "$T/cc"))"; return 2; }
	"$T/t" > "$T/out"
}
cp "$here/devmem-guard-test.c" "$T/test/"
cp "$here/../src/devmem_guard.h" "$T/src/"
WERR="-Wall -Wextra -Werror" run; rc=$?; tail -1 "$T/out"
[ $rc = 0 ] || { grep FAIL "$T/out" | head; echo "devmem guard: FAIL"; exit 1; }
# also: devmem.c itself compiles against the header
$CC -Wall -Wextra -Werror -O1 -o "$T/devmem" "$here/../src/devmem.c" || { echo "devmem.c: compile FAIL"; exit 1; }
killed=0 n=0
for m in 's/BOOTSTATE_KEEP\t\t0x00ffffffU/BOOTSTATE_KEEP\t\t0x00ffff00U/' \
	's/BOOTSTATE_KEEP\t\t0x00ffffffU/BOOTSTATE_KEEP\t\t0x00fffffeU/' \
	's/BOOTSTATE_REASON\t0x000000ffU/BOOTSTATE_REASON\t0x0000ffffU/' \
	's/BOOTSTATE_ONCE\t\t0x00000001U/BOOTSTATE_ONCE\t\t0x00000003U/' \
	's/if (addr != BOOTSTATE_REG || width != 32)/if (width != 32)/' \
	's/if (addr != BOOTSTATE_REG || width != 32)/if (addr != BOOTSTATE_REG)/' \
	's/addr + bytes > BOOTSTATE_REG/addr + bytes > BOOTSTATE_REG + 1/' \
	's/return (cur \& ~BOOTSTATE_REASON) | BOOTSTATE_ONCE;/return BOOTSTATE_ONCE;/' \
	's/return (cur \& ~BOOTSTATE_REASON) | BOOTSTATE_ONCE;/return (cur \& ~BOOTSTATE_KEEP) | BOOTSTATE_ONCE;/' \
	's/return -2;/return 0;/'; do
	n=$((n + 1))
	sed "$m" "$here/../src/devmem_guard.h" > "$T/src/devmem_guard.h"
	if cmp -s "$T/src/devmem_guard.h" "$here/../src/devmem_guard.h"; then echo "MUTANT $n NOT APPLIED: $m"; continue; fi
	if run; then echo "MUTANT $n SURVIVED: $m"; else killed=$((killed + 1)); fi
done
echo "devmem guard mutants: $killed/$n killed"
[ $killed = $n ]
