#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Build hostapd-confcheck (test/hostapd-confcheck.c) on the BUILD host from the
# OS's own hostapd source tree, with the target's .config but no driver
# backend (no libnl needed): hostapd's config parser and checks, run offline.
#   sh test/build-hostapd-confcheck.sh HOSTAPD_SRC WORKDIR
# HOSTAPD_SRC: e.g. <buildroot output>/build/hostapd-2.12 (its hostapd/.config
# is the target's). Writes WORKDIR/hostapd-confcheck; WORKDIR is scratch
# (a copy of the source, the host objects): delete it afterwards.
set -eu
src=${1:?HOSTAPD_SRC}; w=${2:?WORKDIR}
here=$(cd "$(dirname "$0")" && pwd)
[ -f "$src/hostapd/config_file.c" ] || { echo "$src: not a hostapd tree" >&2; exit 1; }
mkdir -p "$w"
rm -rf "$w/src"
cp -a "$src" "$w/src"
cd "$w/src/hostapd"
make -s clean >/dev/null 2>&1 || true
find .. \( -name '*.o' -o -name '*.d' \) -exec rm -f {} +
# the target's options, minus what needs libnl (the nl80211 backend, the
# netlink VLAN code: no parser key depends on them), plus driver "none"
if [ -f .config ]; then cp .config .config.target; else cp defconfig .config.target; fi
# ... plus the IMAGE's own hostapd options, applied here and not trusted from
# HOSTAPD_SRC's .config: a build tree older than an option (CONFIG_OCV,
# CONFIG_SUITEB192 came after int17e) gave a checker that refused the keys the
# image takes ("unknown configuration item 'ocv'"), a false FAIL. The options
# are this tree's: each BR2_PACKAGE_GT_BE98_OS_HOSTAPD_<X>=y of DEFCONFIG
# (default: the mainline image's) and its HOSTAPD_CONFIG_ENABLE / _DISABLE
# lines in gt-be98-os.mk, as Buildroot's hostapd.mk applies them
defc=${DEFCONFIG:-$here/../../../configs/gt-be98_mainline_defconfig}
mk=$here/../gt-be98-os.mk
[ -f "$defc" ] && [ -f "$mk" ] || { echo "$defc / $mk: not found (the image's hostapd options)" >&2; exit 1; }
on=$(sed -n 's/^\(BR2_PACKAGE_GT_BE98_OS_HOSTAPD_[A-Z0-9_]*\)=y$/\1/p' "$defc" | tr '\n' ' ')
awk -v on=" $on " '
	/^ifeq \(\$\(BR2_PACKAGE_GT_BE98_OS_HOSTAPD_[A-Z0-9_]*\),y\)$/ {
		s = $0; sub(/^ifeq \(\$\(/, "", s); sub(/\),y\)$/, "", s); cur = index(on, " " s " ") > 0; next }
	/^endif/ { cur = 0 }
	cur && $1 == "HOSTAPD_CONFIG_ENABLE" && $2 == "+=" { for (i = 3; i <= NF; i++) print "E", $i }
	cur && $1 == "HOSTAPD_CONFIG_DISABLE" && $2 == "+=" { for (i = 3; i <= NF; i++) print "D", $i }
' "$mk" > .config.image
while read -r op o; do
	sed -i -e "/^#* *$o[= ]/d" -e "/^# $o is not set/d" .config.target
	if [ "$op" = E ]; then echo "$o=y" >> .config.target; else echo "# $o is not set" >> .config.target; fi
done < .config.image
echo "image options: $(awk '{ printf "%s%s%s", s, ($1 == "D" ? "-" : "+"), $2; s = " " }' .config.image)" >&2
sed -e 's/^CONFIG_DRIVER_NL80211=y/# CONFIG_DRIVER_NL80211 is not set/' \
    -e 's/^CONFIG_LIBNL32=y/# CONFIG_LIBNL32 is not set/' \
    -e 's/^CONFIG_VLAN_NETLINK=y/# CONFIG_VLAN_NETLINK is not set/' \
    -e '/^CONFIG_DRIVER_NONE/d' .config.target > .config
echo CONFIG_DRIVER_NONE=y >> .config
cp "$here/hostapd-confcheck.c" confcheck.c
cat > confcheck.mk <<'EOF'
# objects live under $(BUILDDIR) (src/build.rules, src/objs.mk)
CCK := confcheck.o
_OBJS_VAR := CCK
include ../src/objs.mk
CC_OBJS = $(filter-out %/hostapd/main.o %/src/drivers/drivers.o,$(OBJS)) $(CCK)
hostapd-confcheck: $(CC_OBJS)
	$(Q)$(LDO) $(LDFLAGS) -o $@ $(CC_OBJS) $(LIBS)
EOF
make -s -j"$(nproc)" -f Makefile -f confcheck.mk hostapd-confcheck CC="${HOSTCC:-gcc}"
cp hostapd-confcheck "$w/hostapd-confcheck"
echo "$w/hostapd-confcheck"
