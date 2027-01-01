#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Rehearsal of the commit from our own OS (build host only, no router): the kernel's slot record write in QEMU with a
# power cut at every program operation (slot-init), then the loader's own code (loader-read.sh) on the same flash states:
# from which slot would the router start?
#   sh board/gt-be98-mainline/nand/rehearsal/slot-run.sh IMAGES_DIR WORK_DIR
# Same needs as run.sh and mkflash.sh. Exit 0 = every gate and every state as expected.
set -eu
H=$(cd "$(dirname "$0")" && pwd); I=${1:?images dir}; W=${2:?work dir}; mkdir -p "$W"; W=$(cd "$W" && pwd)
[ -s "$W/flash/image.data" ] || { rm -rf "$W/flash"; COMMITTED=2 sh "$H/mkflash.sh" "$I" "$W/flash"; }
rm -rf "$W/data"; mkdir -p "$W/data"
python3 - "$W/flash/image.data" "$W/data" <<'P'
import struct, sys, zlib
EB = 131072; d = bytearray(open(sys.argv[1], 'rb').read()); out = sys.argv[2]; be = lambda b: zlib.crc32(b) ^ 0xffffffff
for p in range(0, len(d), EB):	# all erase counters alike: the stock-like attach then moves no block by itself
    h = bytes(d[p:p + 8]) + struct.pack('>Q', 50) + bytes(d[p + 16:p + 60]); d[p:p + 64] = h + struct.pack('>I', be(h))
open(out + '/flat.data', 'wb').write(d)
def record(text, n=256, n2=256, crc=None):
    t = text.ljust(252, b'\0'); return (struct.pack('<III', n, n2, zlib.crc32(t) if crc is None else crc) + t).ljust(1280, b'\0')
for name, r in (('checksum', record(b'COMMITTED=2\0VALID=1,2\0SEQ=122,119\0', crc=1)), ('one_valid_slot', record(b'COMMITTED=2\0VALID=2\0SEQ=122,119\0')), ('lengths', record(b'COMMITTED=2\0VALID=1,2\0SEQ=122,119\0', n=260)),
                ('other_order', record(b'VALID=1,2\0COMMITTED=2\0SEQ=122,119\0')), ('too_long', record(b'COMMITTED=2\0VALID=1,2\0SEQ=122,119\0', n=4096, n2=4096)), ('two_digits', record(b'COMMITTED=22\0VALID=1,2\0SEQ=122,119\0'))):
    for vol, ext in ((1, 'vid'), (2, 'vid2')):
        v = struct.pack('>4sBBBBII4sIIII4sQ12s', b'UBI!', 1, 2, 1, 0, vol, 0, b'', 1280, 1, 0, be(r), b'', 1 << 40, b''); v += struct.pack('>I', be(v)); assert len(v) == 64
        open('%s/bad_%s.%s' % (out, name, ext), 'wb').write(v.ljust(2048, b'\xff'))
    open('%s/bad_%s.data' % (out, name), 'wb').write(r.ljust(2048, b'\0')); open('%s/bad_%s.raw' % (out, name), 'wb').write(r)
P
export SCRATCH=${SCRATCH:-$W/build}; r=0
RH_KCONF="-e DEBUG_KERNEL -e PROVE_LOCKING -e DEBUG_ATOMIC_SLEEP" RH_INIT="$H/slot-init" RH_DATA="$W/data" RH_LOOPS=${RH_LOOPS:-120} sh "$H/run.sh" "$W/flash" > "$W/run.out" 2>&1 || r=1
grep -aE '^(RH|GATE)|REHEARSAL' "$W/run.out" | grep -vE ' PASS$' || true
echo "gates passed in the emulator: $(grep -acE '^GATE .* PASS$' "$W/run.out")"
sh "$H/loader-read.sh" "$W/loader"
python3 - "$SCRATCH/console.log" "$W" <<'P' || r=1
import base64, re, subprocess, sys
log, W = sys.argv[1:]; pages = {}
for m in re.finditer(rb'^PAGES (\d) (\d+) (\S+)', open(log, 'rb').read(), re.M):
    b = base64.b64decode(m[3]); assert len(b) == 6144; pages[int(m[1])] = (int(m[2]), [b[i:i + 2048] for i in (0, 2048, 4096)])
assert sorted(pages) == [1, 2], 'no PAGES lines'
bad = n = 0
def lay(c, v, d, flip=None):	# the block of copy c with the first v bytes of its header page and d of its data page
    peb, (ec, vid, dat) = pages[c]; f = '%s/peb%d' % (W, c); cut = lambda p, k: p[:k].ljust(2048, b'\xff')
    b = bytearray(ec + cut(vid, v) + cut(dat, d))
    if flip: b[flip] ^= 0x5a
    open(f, 'wb').write(b.ljust(131072, b'\xff')); return '%d:0:%s' % (peb, f)
def ask(name, want, *over):
    global bad, n
    o = subprocess.run([W + '/loader/loader-read', W + '/flash/image.data', *over], capture_output=True, text=True).stdout.strip().split('\n')[-1]; n += 1	# before it: what the loader's code prints itself
    if o != want: bad += 1; print('LOADER FAIL %s: %s, expected %s' % (name, o, want))
ask('before', 'slot 2 copy 1')
done = lay(1, 2048, 2048); steps = list(range(0, 70)) + [128, 512, 2048]; data = list(range(0, 64)) + [100, 263, 264, 512, 1000, 1279]
for v in steps: ask('copy 1, header page %d bytes' % v, 'slot 2 copy 1', lay(1, v, 0))
for d in data: ask('copy 1, data page %d bytes' % d, 'slot 2 copy 1' if open(W + '/peb1', 'rb') and pages[1][1][2][:d].ljust(1280, b'\xff') != pages[1][1][2][:1280] else 'slot 1 copy 1', lay(1, 2048, d))
ask('copy 1 done', 'slot 1 copy 1', lay(1, 2048, 2048)); ask('copy 1 done, one wrong byte in its header', 'slot 2 copy 1', lay(1, 2048, 2048, 2048 + 20)); ask('copy 1 done, one wrong byte in its data', 'slot 2 copy 1', lay(1, 2048, 2048, 4096 + 22))
lay(1, 2048, 2048)
for v in steps: ask('copy 2, header page %d bytes' % v, 'slot 1 copy 1', done, lay(2, v, 0))
for d in data: ask('copy 2, data page %d bytes' % d, 'slot 1 copy 1', done, lay(2, 2048, d))
ask('both done', 'slot 1 copy 1', done, lay(2, 2048, 2048))
# copy 1 gone for good (both its blocks): the loader goes on to copy 2
import struct
img = open(W + '/flash/image.data', 'rb').read(); old = [i // 131072 for i in range(0, len(img), 131072) if img[i + 2048:i + 2052] == b'UBI!' and struct.unpack('>I', img[i + 2056:i + 2060])[0] == 1]
assert len(old) == 1
ask('copy 1 gone, copy 2 old', 'slot 2 copy 2', '%d:0:-' % old[0]); ask('copy 1 gone, copy 2 new', 'slot 1 copy 2', '%d:0:-' % old[0], lay(2, 2048, 2048))
print('LOADER %s: %d flash states, %d not as expected' % ('FAIL' if bad else 'PASS', n, bad)); sys.exit(bad > 0)
P
[ $r = 0 ] && echo "SLOT REHEARSAL PASSED" || { echo "SLOT REHEARSAL FAILED (see $W/run.out)"; exit 1; }
