#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# A flash for the rehearsal without a dump of a box: the box's volume table
# (ids, names, types, erase block counts of the README), the two slots filled
# from a finished image, a used file system in jffs2, erase counters and a
# shuffled block order as on a flash that has been in use. No box data in it.
#
#   [COMMITTED=2] mkflash.sh <images dir of the build> <new output directory>
#
# Writes image.data and SHA256SUMS; run.sh takes the directory as BACKUP_DIR.
# Needs ubinize and mkfs.ubifs of the build host (mtd-utils) and python3.
set -eu
I=${1:?images dir}; D=${2:?output directory}
for f in ml-bootfs.itb rootfs.squashfs; do [ -s "$I/$f" ] || { echo "no $I/$f"; exit 1; }; done
for c in ubinize mkfs.ubifs python3; do command -v $c > /dev/null || { echo "no $c on this host"; exit 1; }; done
mkdir "$D"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
L=126976	# data bytes of an erase block: 128 KiB less the two header pages
mkdir -p "$T/fs/mainline-os" "$T/fs/nvram"
i=0; while [ $i -lt 60 ]; do head -c $((i * 9000 + 100)) "$I/rootfs.squashfs" | tail -c $((i * 4000 + 100)) > "$T/fs/nvram/f$i"; i=$((i + 1)); done
mkfs.ubifs -m 2048 -e $L -c 430 -r "$T/fs" -o "$T/jffs2"
# the loader's slot record: two lengths, CRC32, text (COMMITTED=<slot>, default 1)
python3 -c '
import struct, sys, zlib
d = (b"COMMITTED=" + sys.argv[1].encode() + b"\0VALID=1,2\0SEQ=122,119\0\0 00 000200 0 0 \"brcmnand\"").ljust(252, b"\0")
sys.stdout.buffer.write((struct.pack("<III", 256, 256, zlib.crc32(d)) + d).ljust(1280, b"\0"))' "${COMMITTED:-1}" > "$T/m"
cp "$T/m" "$T/m2"
head -c 13735420 "$I/ml-bootfs.itb" > "$T/bootfs2"
v() { # id name type erase-blocks [file]
	printf '[%s]\nmode=ubi\nvol_id=%s\nvol_name=%s\nvol_type=%s\nvol_size=%s\n' "$2" "$1" "$2" "$3" $(($4 * L))
	[ -z "${5:-}" ] || printf 'image=%s\n' "$5"
}
{
	v 1 metadata1 static 1 "$T/m"; v 2 metadata2 static 1 "$T/m2"
	v 3 bootfs1 static 397 "$I/ml-bootfs.itb"; v 4 rootfs1 dynamic 265 "$I/rootfs.squashfs"
	v 5 bootfs2 static 397 "$T/bootfs2"; v 6 rootfs2 dynamic 400 "$I/rootfs.squashfs"
	v 10 defaults dynamic 8 "$T/m"; v 11 data dynamic 8; v 13 jffs2 dynamic 430 "$T/jffs2"
} > "$T/cfg"
ubinize -o "$T/ubi" -p 131072 -m 2048 -O 2048 -s 2048 -Q 1 "$T/cfg"
python3 - "$T/ubi" "$D/image.data" <<'P'
import random, struct, sys, zlib
EB, N = 131072, 2024
d = open(sys.argv[1], 'rb').read(); R = random.Random(98)
b = [d[i:i + EB].ljust(EB, b'\xff') for i in range(0, len(d), EB)]
assert len(b) < N and all(p[:4] == b'UBI#' for p in b)
b += [b[0][:64].ljust(EB, b'\xff')] * (N - len(b))	# free blocks: an erase counter header alone
R.shuffle(b)
def counter(p):		# another erase counter for each block, as after years of use
    h = p[:8] + struct.pack('>Q', R.randrange(20, 900)) + p[16:60]
    return h + struct.pack('>I', zlib.crc32(h) ^ 0xffffffff) + p[64:]
open(sys.argv[2], 'wb').write(b''.join(map(counter, b)))
P
(cd "$D" && sha256sum image.data > SHA256SUMS && cat SHA256SUMS)
