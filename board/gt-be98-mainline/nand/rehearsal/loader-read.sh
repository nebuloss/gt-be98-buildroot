#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Build, for the build host, a program that answers "which slot would the boot loader start from this flash?" with the
# loader's own code: U-Boot's UBI reader (ubispl.c, v2019.07, the version the GT-BE98's loader is made from, unchanged
# there) and the slot choice of the vendor's GPL tree (get_fit_load_vol_id(), validate_metadata()). The files are fetched,
# checked against the sums below and compiled as they are; nothing of them is kept in this repository.
#
#   sh loader-read.sh DIR          -> DIR/loader-read IMAGE [PEB:OFFSET:FILE ...]   (FILE laid over the image; '-' = 0xff)
#   prints  "slot N copy M"  (M = 1, 2, or 0: no record, default slot)
set -eu
D=${1:?directory}; mkdir -p "$D/linux" "$D/ubispl" "$D/ubi"; cd "$D"
UP=https://raw.githubusercontent.com/u-boot/u-boot/v2019.07
VE=https://raw.githubusercontent.com/gnuton/asuswrt-merlin.ng/ad42d5e81a53bc20e6d583f1b8e1748d09f964c8/release/src-rt-5.04behnd.4916/bootloaders/u-boot-2019.07
get() {	# sha256 file url
	[ -s "$2" ] || curl -sf --max-time 60 -o "$2" "$3" || { echo "not fetched: $3"; exit 1; }
	echo "$1  $2" | sha256sum -c --quiet - || exit 1; }
get 83f247e4baceb9e45fa6aaf6484971daca19aae30f94e24d98507c2c26ac6f27 ubispl/ubispl.c $UP/drivers/mtd/ubispl/ubispl.c
get 10ef3481b526b4980a884ee2973eb2506f7a872852a4dc9431d21520e97bf683 ubispl/ubispl.h $UP/drivers/mtd/ubispl/ubispl.h
get f0f1c40dd4758cfcab3e37c690c53615c43f6a140f96b146f457f3e1b7519104 ubispl/ubi-wrapper.h $UP/drivers/mtd/ubispl/ubi-wrapper.h
get a2d3a4f0a261aad0f02da2671bf357de32130bc0fe6755020a8aa015503edb31 ubi/ubi-media.h $UP/drivers/mtd/ubi/ubi-media.h
get 34adb649adfba3324d2bc3d75542d27c03c280315eccf629b0621bd8b1a9c4e2 ubispl_pub.h $UP/include/ubispl.h
get 602c444bc48302540dffdf0212d00f00219d8b741ce5d315881a318207024769 board_tpl.c $VE/board/broadcom/bcmbca/board_tpl.c
get cb2e14554a21fd3e9e832b3622aec46ce386b40dd533df950992f37877e2ae3d spl_env.c $VE/board/broadcom/bcmbca/spl_env.c
get 7d0a1ae9f9cbc1febaab0bccbfbe9e330c73a854c0f2e67db5430ee079598488 bca_common.c $VE/board/broadcom/bcmbca/bca_common.c
cp ubispl_pub.h ubispl.h
cat > common.h <<'C'
#pragma once
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <stdbool.h>
#include <endian.h>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64; typedef unsigned long ulong; typedef unsigned int uint;
#include <stddef.h>
#include <errno.h>
#include <ctype.h>
#include <linux/types.h>
#define simple_strtoul strtoul
#define be16_to_cpu be16toh
#define be32_to_cpu be32toh
#define be64_to_cpu be64toh
#define cpu_to_be32 htobe32
#define __packed __attribute__((packed))
#define CONFIG_SPL_UBI_MAX_VOL_LEBS 1024
#define CONFIG_SPL_UBI_MAX_PEB_SIZE 131072
#define CONFIG_SPL_UBI_MAX_PEBS 4096
#define CONFIG_SPL_UBI_VOL_IDS 8
#define BITS_PER_LONG 64
#define BITS_TO_LONGS(n) (((n) + 63) / 64)
#define DECLARE_BITMAP(n, b) unsigned long n[BITS_TO_LONGS(b)]
static inline int test_bit(int n, const unsigned long *a) { return a[n / 64] >> (n % 64) & 1; }
static inline void generic_set_bit(int n, unsigned long *a) { a[n / 64] |= 1UL << (n % 64); }
static inline void generic_clear_bit(int n, unsigned long *a) { a[n / 64] &= ~(1UL << (n % 64)); }
static inline int __test_and_set_bit(int n, unsigned long *a) { int r = test_bit(n, a); generic_set_bit(n, a); return r; }
static inline int __test_and_clear_bit(int n, unsigned long *a) { int r = test_bit(n, a); generic_clear_bit(n, a); return r; }
#define test_and_set_bit __test_and_set_bit
#define __set_bit generic_set_bit
#define __clear_bit generic_clear_bit
#define ALIGN(x, a) (((x) + (a) - 1) / (a) * (a))
#define roundup(x, y) ((((x) + ((y) - 1)) / (y)) * (y))
#define DIV_ROUND_UP(n, d) (((n) + (d) - 1) / (d))
#define min_t(t, a, b) ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define WATCHDOG_RESET() do { } while (0)
#define debug(...) do { } while (0)
#define CONFIG_IS_ENABLED(x) 0
u32 crc32_le(u32 c, const u8 *p, size_t n);
C
cat > linux/crc32.h <<'C'
#define crc32(seed, data, length) crc32_le(seed, (const u8 *)(data), length)
C
# the vendor's two functions and what they call, cut out of the files as they are
{ echo '#include "common.h"'; echo '#include "ubispl_pub.h"'; cat <<'C'
typedef struct { uint32_t crc; unsigned char data[1]; } env_t;
typedef struct { struct ubispl_info ubi_info; } bcaspl_part_info;
#define ACTIVE_IMGIDX_MAX 2
#define ACTIVE_IMGIDX_BOOTSTRAP 3
#define IMAGE_VOL_ID_1 3
#define IMAGE_VOL_ID_2 5
#define SPL_EA_IMAGE_FB 1
#define BCM_BOOT_REASON_ACTIVATE 1
#define SW_RESET_STATUS 1
static struct { int last_reset_reason, active_image; } sdk_ctx;
static struct { int early_flags; } tpl, *tplparams = &tpl;
static char buffer[1 << 20]; static int copy;
static void *spl_get_load_buffer(int a, int b) { return buffer; }
static int get_raw_metadata(void *b, bcaspl_part_info *info, int n)
{ static const int vol[] = { 1, 2 }; struct ubispl_load v;
  if (n > 1) { copy = 0; return 0; }
  copy = n + 1; v.vol_id = vol[n]; v.load_addr = b; return ubispl_load_volumes(&info->ubi_info, &v, 1) < 0 ? -1 : 1; }
static uint32_t crc32(uint32_t c, const void *p, size_t n) { return ~crc32_le(~c, p, n); }
#define printf(...) fprintf(stderr, __VA_ARGS__)
C
  sed -n '/^int parse_env_nums(/,/^}/p' bca_common.c
  # the loader passes no place for the suffixes and the function writes there all the same: address 0 is memory on the router, here it is a crash
  echo 'static char nowhere[8]; static inline int parse_env_nums_sfx(const char *s, int n, unsigned long *a, char *x) { return parse_env_nums(s, n, a, x ? x : nowhere); }'
  echo '#define parse_env_nums parse_env_nums_sfx'
  sed -n '/^char \*find_spl_env_val(/,/^}/p; /^int get_spl_env_val(/,/^}/p; /^int validate_metadata(/,/^}/p' spl_env.c
  # of several: the one that reads the record (the others are for boards with a secure monitor or other flash)
  awk '/^int get_fit_load_vol_id\(bcaspl_part_info \*info, int try_another\)$/ { k = 1 } k { print } k && /^}/ { exit }' board_tpl.c
  cat <<'C'
#undef printf
static u8 *img;
static int rd(int pnum, int offset, int len, void *dst) { memcpy(dst, img + (size_t)pnum * 131072 + offset, len); return 0; }
u32 crc32_le(u32 c, const u8 *p, size_t n) { while (n--) { c ^= *p++; for (int i = 0; i < 8; i++) c = c >> 1 ^ (c & 1 ? 0xedb88320 : 0); } return c; }
int main(int argc, char **argv)
{ static u8 scan[64 << 20]; size_t size = 2024UL * 131072; FILE *f = fopen(argv[1], "rb"); int i, vol, peb, off; char name[4096];
  img = malloc(size); if (!f || fread(img, 1, size, f) != size) { puts("image?"); return 2; }
  for (i = 2; i < argc; i++) { if (sscanf(argv[i], "%d:%d:%4095s", &peb, &off, name) != 3) return 2;
    if (!strcmp(name, "-")) { memset(img + peb * 131072UL + off, 0xff, 131072 - off); continue; }
    f = fopen(name, "rb"); if (!f) return 2; fread(img + peb * 131072UL + off, 1, 131072 - off, f); fclose(f); }
  bcaspl_part_info p = { { (void *)scan, 131072, 2048, 4096, 2024, 0, 0, rd } };
  vol = get_fit_load_vol_id(&p, 0);
  printf("slot %d copy %d\n", vol == 5 ? 2 : 1, copy); return 0; }
C
} > pick.c
gcc -O1 -w -I. -o loader-read ubispl/ubispl.c pick.c
