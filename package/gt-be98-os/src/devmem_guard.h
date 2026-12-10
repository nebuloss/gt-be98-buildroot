/* SPDX-License-Identifier: GPL-2.0 */
/*
 * devmem_guard.h - the boot-state register guard of devmem.c, as pure
 * functions (host-tested: package/gt-be98-os/test/devmem-guard-test.sh).
 *
 * 0xff802628 is the boot-state register:
 *   [31:24] the post-code byte (ours: the be98pc earlycon, gt-be98-postcode)
 *   [23:8]  the loader's own state, incl. the previous boot's reason in
 *           [15:8] (measured: stock 0x..e30034, our OS after a one-shot
 *           0xfbe30100)
 *   [7:0]   the boot reason; 0x01 = the one-shot request ("boot once"),
 *           what stock's bcm_bootstate 3 leaves (reset_reason 1): the next
 *           reset boots the NON-COMMITTED slot once (measured on the
 *           RT-BE86U 2026-12-10), and the loader consumes the request.
 * A plain write may change [31:24] only. The one exception (owner,
 * 2026-12-10): --boot-once sets [7:0] to 0x01 and keeps every other bit.
 * gt-be98-boot-other-slot checks that the booted slot is the committed one.
 */
#ifndef DEVMEM_GUARD_H
#define DEVMEM_GUARD_H
#include <stdint.h>

#define BOOTSTATE_REG		0xff802628ULL
#define BOOTSTATE_KEEP		0x00ffffffU	/* plain writes: never change these */
#define BOOTSTATE_REASON	0x000000ffU	/* --boot-once: only this field ... */
#define BOOTSTATE_ONCE		0x00000001U	/* ... and only to this value */

/* a plain write of VAL (WIDTH bits) at ADDR, the register now holding CUR:
 * 0 = allowed, -1 = refused (overlaps the register and is not one 32-bit
 * word), -2 = refused (would change bits [23:0]) */
static inline int bootstate_write_ok(uint64_t addr, unsigned int width,
				     uint32_t cur, uint64_t val)
{
	unsigned int bytes = width / 8;

	if (!(addr < BOOTSTATE_REG + 4 && addr + bytes > BOOTSTATE_REG))
		return 0;
	if (addr != BOOTSTATE_REG || width != 32)
		return -1;
	if ((cur ^ (uint32_t)val) & BOOTSTATE_KEEP)
		return -2;
	return 0;
}

/* the one value --boot-once writes, the register now holding CUR */
static inline uint32_t bootstate_once_value(uint32_t cur)
{
	return (cur & ~BOOTSTATE_REASON) | BOOTSTATE_ONCE;
}
#endif
